# frozen_string_literal: true

require "json"
require "tmpdir"
require "shellwords"
require "fileutils"
require_relative "git"
require_relative "signatures"
require_relative "script_runner"
require_relative "executors/script"
require_relative "executors/fallback"

module Wf
  # `wf agree <step> <script>` (cycle hardening-and-promotion 03): how often a
  # candidate script, as a fallback: script for the step, would have decided
  # the way the agent did. Every accepted result of the step (and of its
  # numbered copies, review_1, review_2, ...) in the state directory is
  # replayed: the script gets a script step's input, with the recorded
  # commit checked out in a scratch worktree, and its answer is judged as a
  # live fallback step judges it (Executors::Fallback.verdict). Only a
  # decision counts: an escalation goes to the agent, so it never disagrees.
  #
  # It reads the log and never writes to it; no agent runs and no tab opens.
  # Disagreements the owner accepts, with a reason, are kept next to the
  # script in <script>.accepted, one "<run>/<step>  <why>" per line; any
  # other disagreement fails the report.
  class Agree
    class Error < StandardError; end

    TIMEOUT = 60
    # The commit a step saw, for logs from before step.commit: the delivery
    # that followed it (bin/deliver's line), whose base is where the branch it
    # names was just before, in that branch's reflog.
    DELIVERED = /^delivered \S+ to (?<branch>\S+) at (?<sha>\h{7,40})\b/

    # A recorded result of the step, and the code it was decided on.
    # skipped: why it cannot be replayed, or nil. nth: which entry of the
    # step in its run this is (a review that asked for changes, then the
    # next one), so the key names each: r-1866/review_4, r-1866/review_4#2.
    Entry = Struct.new(:run, :workflow, :request, :step, :exit, :exits, :role, :text, :commit, :base, :head, :subdir,
                       :skipped, :nth, keyword_init: true) do
      def label = nth > 1 ? "#{step}##{nth}" : step
      def key = "#{run}/#{label}"
    end

    # outcome: :agree, :disagree or :escalated; answer: the script's exit, or
    # nil; said: its text or note.
    Replayed = Struct.new(:entry, :outcome, :answer, :said, :diff, keyword_init: true)

    # label: the script as the owner named it, for the report's lines.
    def initialize(store:, repo:, step:, script:, label: script, env: ENV.to_h, scripts: ScriptRunner.new, wf_bin_dir: nil)
      @store = store
      @repo = repo
      @step = step
      @script = File.expand_path(script, repo)
      @script_arg = label
      @env = env
      @scripts = scripts
      @wf_bin_dir = wf_bin_dir
      raise Error, "wf agree: #{script} is not an executable file" unless File.file?(@script) && File.executable?(@script)
    end

    def accepted_path = "#{@script}.accepted"

    # { "<run>/<step>" => why }
    def accepted
      return {} unless File.file?(accepted_path)

      File.readlines(accepted_path, chomp: true).each_with_object({}) do |line, h|
        key, why = line.strip.split(/\s+/, 2)
        h[key] = why.to_s if key && !key.start_with?("#")
      end
    end

    def accept!(key, why)
      File.write(accepted_path, "#{key}  #{why.gsub(/\s+/, " ").strip}\n", mode: "a")
    end

    # Every recorded result of the step, oldest run first.
    def entries
      runs = @store.runs.map { |r| [r, @store.events(r)] }
      runs.sort_by { |r, ev| [ev.first&.fetch("ts", "").to_s, r] }.flat_map { |run, events| entries_of(run, events) }
    end

    # Replays each entry that has its code, in one scratch worktree.
    def replay(list = entries)
      todo = list.reject(&:skipped)
      return [] if todo.empty?

      Dir.mktmpdir("wf-agree") do |tmp|
        wt = File.join(tmp, "worktree")
        Git.git!(@repo, "worktree", "add", "--quiet", "--detach", wt, todo.first.commit,
                 fail: "wf agree: could not make a scratch worktree")
        begin
          todo.map { |e| replay_one(e, wt, tmp) }
        ensure
          Git.git!(@repo, "worktree", "remove", "--force", wt, fail: "wf agree: could not remove #{wt}")
        end
      end
    end

    # The report as text, and whether it passes (no disagreement that is
    # not accepted).
    def render(list, replayed, accepted = self.accepted)
      skipped = list.select(&:skipped)
      why = skipped.group_by(&:skipped).map { |reason, es| "#{es.size} #{reason}" }
      lines = ["replayed #{replayed.size} of #{list.size} recorded #{@step} results" \
               "#{" (#{skipped.size} skipped: #{why.join(", ")})" unless skipped.empty?}", ""]
      decided = replayed.reject { |r| r.outcome == :escalated }
      agree = decided.count { |r| r.outcome == :agree }
      roles = replayed.map { |r| r.entry.role }.compact.uniq
      to = roles.size == 1 ? roles.first : "the agent"
      lines += table([["decided by the script", decided.size.to_s, "agree #{agree}", "disagree #{decided.size - agree}"],
                      ["escalated to #{to}", (replayed.size - decided.size).to_s, "", ""]])
      dis = decided.select { |r| r.outcome == :disagree }
      open, ok = dis.partition { |r| !accepted.key?(r.entry.key) }
      unless open.empty?
        lines += ["", "disagreements"]
        open.each do |r|
          e = r.entry
          lines << "  #{row(r)}"
          pad = " " * (e.run.length + 4)
          lines << "#{pad}diff: #{r.diff}"
          lines << "#{pad}#{e.role || "agent"} said: #{quote(e.text)}"
          lines << "#{pad}script said: #{quote(r.said)}"
        end
      end
      lines += ["", "accepted", *ok.map { |r| "  #{row(r)}  (#{accepted[r.entry.key]})" }] unless ok.empty?
      unless open.empty?
        lines += ["", "accept with: wf agree #{@step} #{@script_arg} --accept #{open.first.entry.key} \"<why>\""]
      end
      ["#{lines.map(&:rstrip).join("\n")}\n", open.empty?]
    end

    private

    def row(r) = "#{r.entry.run}  #{r.entry.label}  #{r.entry.role || "agent"}: #{r.entry.exit}  script: #{r.answer}"

    def quote(text)
      head = text.to_s.strip.lines.first.to_s.strip
      head = "#{head[0, 117]}..." if head.length > 120
      "\"#{head}\""
    end

    def table(rows)
      widths = rows.transpose.map { |col| col.map(&:length).max }
      rows.map { |r| "  #{r.each_with_index.map { |c, i| c.ljust(widths[i]) }.join("   ")}" }
    end

    def step?(name) = name == @step || name.match?(/\A#{Regexp.escape(@step)}_\d+\z/)

    def entries_of(run, events)
      s = Signatures.project(events)
      results = s.completed + [s.report].compact.reject { |r| s.completed.any? { |c| c["id"] == r["id"] } }
      wt = events.find { |e| e["type"] == "worktree.created" }&.dig("payload")
      request = events.find { |e| e["type"] == "run.started" }&.dig("payload", "request_ref")
      seen = Hash.new(0)
      results.each_with_index.filter_map do |c, i|
        next unless step?(c["step"])

        seen[c["step"]] += 1
        entered = events.select { |e| e["type"] == "step.entered" && e.dig("payload", "to") == c["step"] && e["seq"] < c["seq"] }.last
        note = events.find do |e|
          e["type"] == "step.commit" && e.dig("payload", "step") == c["step"] && e.dig("payload", "at") == "entered" &&
            e["seq"] > entered["seq"] && e["seq"] < c["seq"]
        end&.dig("payload")
        commit, base, skipped = note ? [note["commit"], note["base"], nil] : inferred(results.drop(i + 1), c["step"])
        skipped ||= "commit gone" unless commit?(commit) && commit?(base)
        Entry.new(run: run, workflow: s.workflow, request: request && blob(request), step: c["step"], exit: c["exit"],
                  exits: entered.dig("payload", "exits") || DEFAULT_EXITS, role: c["role"], text: blob(c["text_ref"]),
                  commit: commit, base: base, head: wt&.dig("head"), subdir: subdir(events, wt), skipped: skipped,
                  nth: seen[c["step"]])
      end
    end

    # [commit, base, skipped] from the delivery that followed, before the
    # step came round again.
    def inferred(later, step)
      later.each do |c|
        break if c["step"] == step

        m = DELIVERED.match(blob(c["text_ref"]).to_s) or next
        sha = resolve(m[:sha]) or return [nil, nil, "commit gone"]
        base = before_in_reflog(m[:branch], sha) or return [nil, nil, "not in #{m[:branch]}'s reflog"]
        return [sha, base, nil]
      end
      [nil, nil, "no commit recorded"]
    end

    def before_in_reflog(branch, sha)
      @reflogs ||= {}
      log = @reflogs[branch] ||= begin
        Git.git!(@repo, "reflog", "show", "--format=%H", "refs/heads/#{branch}", "--", fail: "").split("\n")
      rescue Git::Error
        []
      end
      i = log.index(sha)
      i && log[i + 1]
    end

    def resolve(sha)
      Git.git!(@repo, "rev-parse", "--verify", "--quiet", "#{sha}^{commit}", fail: "").strip
    rescue Git::Error
      nil
    end

    def commit?(sha) = sha.is_a?(String) && !resolve(sha).nil?

    def subdir(events, wt)
      cwd = events.find { |e| e["type"] == "session.opened" }&.dig("payload", "cwd")
      return "" unless wt && cwd&.start_with?("#{wt["path"]}/")

      cwd.delete_prefix("#{wt["path"]}/")
    end

    def blob(ref)
      @store.blob(ref)
    rescue Store::Error
      ""
    end

    def replay_one(e, wt, tmp)
      Git.git!(wt, "checkout", "--quiet", "--force", "--detach", e.commit, fail: "wf agree: could not check out #{e.commit}")
      Git.git!(wt, "clean", "-fdxq", fail: "wf agree: could not clean the scratch worktree")
      cwd = e.subdir.empty? || !Dir.exist?(File.join(wt, e.subdir)) ? wt : File.join(wt, e.subdir)
      input = JSON.generate({ run: e.run, workflow: e.workflow, step: e.step, request: e.request, worktree: wt, cwd: cwd,
                              commit: e.commit, base: e.base })
      state = File.join(tmp, "state")
      FileUtils.mkdir_p(state)
      env = @env.merge("WF_STATE_DIR" => state, "WF_RUN" => e.run, "WF_STEP" => e.step, "WF_WORKTREE" => wt,
                       "WF_ROLE" => nil, "WF_BASE" => e.head,
                       "PATH" => [@wf_bin_dir, @env["PATH"]].compact.join(File::PATH_SEPARATOR))
      command = Shellwords.escape(@script)
      res = @scripts.call(command: command, cwd: cwd, env: env, stdin: input, timeout: TIMEOUT)
      text = res.stdout
      text += "\n[wf: #{@script_arg} timed out after #{TIMEOUT}s]\n" if res.timed_out
      ran = Executors::Script::Ran.new(command: @script_arg, result: res, text: text)
      verdict, note = Executors::Fallback.verdict(e.exits, ran)
      return Replayed.new(entry: e, outcome: :escalated, said: note) unless verdict

      outcome = verdict["exit"] == e.exit ? :agree : :disagree
      Replayed.new(entry: e, outcome: outcome, answer: verdict["exit"], said: verdict["text"].to_s,
                   diff: (diff(e) if outcome == :disagree))
    end

    # "lib/b.rb (1 line)", "a, b, c and 2 more (40 lines)".
    def diff(e)
      rows = Git.git!(@repo, "diff", "--numstat", "#{e.base}...#{e.commit}", fail: "").split("\n").map { |l| l.split("\t", 3) }
      return "empty" if rows.empty?

      n = rows.sum { |a, d, _| a.to_i + d.to_i }
      files = rows.map(&:last)
      names = files.size > 3 ? "#{files.first(3).join(", ")} and #{files.size - 3} more" : files.join(", ")
      "#{names} (#{n} line#{"s" unless n == 1})"
    rescue Git::Error
      "unknown"
    end
  end
end

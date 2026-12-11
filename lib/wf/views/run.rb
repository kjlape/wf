# frozen_string_literal: true

require "json"
require "time"
require_relative "../definition"
require_relative "../projection"
require_relative "../signatures"
require_relative "support"
require_relative "inbox"
require_relative "../executors/cleanup"

module Wf
  module Views
    # One run: the TUI's run screen as a pure function of what the store
    # returns, plus the plain-text rendering `wf show` prints. Like the inbox,
    # it takes now as an argument and needs no gem.
    #
    #   header     run, workflow, state (stale when no runner holds the run's lock),
    #              step, turns, worktree, blocked reason, times resumed, when
    #              and why it was paused, why the daemon did not resume it,
    #              whether a terminal holds it (terminal; build's held, as
    #              Views.in_terminal? takes it), when and how it moved to the
    #              daemon (cycle detach 05)
    #   steps      one row per step.entered, oldest first
    #   sessions   one row per agent window, with the run's mux kind
    #   anomalies  as the projection records them
    #   tail       the last TAIL events
    module Run
      class RefError < StandardError; end

      # question: the run's open question (Question), or nil.
      View = Struct.new(:header, :steps, :sessions, :anomalies, :tail, :question, keyword_init: true)
      # status: :open, :answered (not yet delivered) or :delivered. via: the
      # fold's {hook, author, url} for an answer given through a hook, else nil.
      Question = Struct.new(:step, :role, :text, :answer, :status, :seq, :options, :picked, :via, keyword_init: true)
      # dismissed: { seq:, age:, note: } once the owner dismissed a blocked run.
      Header = Struct.new(:run, :workflow, :state, :step, :turns, :worktree, :blocked_reason, :halt_message,
                          :dismissed, :asked, :resumed, :inputs, :paused, :not_resumed, :terminal, :detached,
                          keyword_init: true)
      # by: the role, "script <name>", "human <role>", "<role>, after <script>
      # escalated" (fallback:), or nil when nothing performed the step (done,
      # or a step that never opened a turn).
      # outcome: the accepted exit, "open" while the step is current in a
      # running run, else nil. duration: seconds until the next step.entered
      # or run.ended, or until now. ref: the accepted result's blob. commit:
      # the branch's commit the step reported at (or started at, while it is
      # open), from step.commit; nil without one. via: the fold's {hook, author,
      # url} for an owner's answer given through a hook, else nil.
      Step = Struct.new(:step, :by, :human, :trigger, :outcome, :duration, :ref, :commit, :fallback, :via, keyword_init: true) do
        # Who decided a step whose script has a fallback, once it is decided:
        # "review_3 approve (script precheck)" or "review_3 changes (reviewer,
        # after precheck escalated)". nil for any other step.
        def decided = (fallback && outcome && outcome != "open" ? "#{step} #{outcome} (#{by})" : nil)
      end
      # mux: the run's mux kind ("herdr" for a log that recorded none).
      Session = Struct.new(:role, :mux, :window, :pane, :status, keyword_init: true)
      Event = Struct.new(:seq, :age, :type, :author, :summary, keyword_init: true)

      TAIL = 20
      REF = /\A[0-9a-f]{64}\z/
      MIN_PREFIX = 8
      SHORT = 12
      COMMIT = 7
      SUMMARY_VALUE = 40

      module_function

      def build(store, run:, now:, held: nil)
        events = store.events(run)
        s = Signatures.project(events)
        live = live?(store, run, s)
        state = s.running? && !live ? :stale : s.state
        wt = events.find { |e| e["author"] == Projection::RUNNER && e["type"] == "worktree.created" }&.dig("payload")
        resumed, detached = moves(events)
        View.new(
          header: Header.new(run: run, workflow: s.workflow, state: state, step: s.step, turns: s.turns,
                             blocked_reason: s.blocked_reason, halt_message: s.halt_message,
                             dismissed: dismissed(store, events, s, now), asked: Views.asked(store, s.question),
                             resumed: resumed, detached: detached,
                             paused: s.paused,
                             not_resumed: s.not_resumed&.[](:reason),
                             terminal: live && Views.in_terminal?(store, run, held),
                             inputs: events.find { |e| e["type"] == "run.started" }&.dig("payload", "inputs"),
                             worktree: wt && { path: wt["path"], branch: wt["branch"], base: wt["base"], head: wt["head"] }),
          steps: steps(events, s, now),
          sessions: s.sessions.map do |role, x|
            Session.new(role: role, mux: s.mux&.dig(:kind) || "herdr", window: x[:window_id], pane: x[:pane_id],
                        status: x[:status])
          end,
          anomalies: s.anomalies,
          tail: events.last(TAIL).map { |e| tail_event(e, now) },
          question: question(store, s.question)
        )
      end

      # How the run changed runners: [resumed, detached]. resumed counts the
      # times a runner took the run back after its own died (nil for none);
      # the run.started that follows a run.detached is not one of them.
      # detached: { at:, via: } of the latest run.detached the daemon's child
      # took, a run.started with another pid than the runner that detached
      # (a runner that kept the run keeps its pid), and not another
      # terminal's (run.started's holder, where the log has it): that one is
      # a resume; nil for none.
      def moves(events)
        resumed = 0
        detached = pending = pid = nil
        events.each do |e|
          case e["type"]
          when "run.detached" then pending = [e, pid]
          when "run.started"
            p = e["payload"] || {}
            kept = pending && p["pid"] == pending[1]
            if pending && !kept && p["holder"] != "terminal"
              detached = { at: pending[0]["ts"], via: pending[0].dig("payload", "via") }
            elsif p["cause"] == "resume" && !kept
              resumed += 1
            end
            pending = nil
            pid = p["pid"]
          end
        end
        [(resumed if resumed.positive?), detached]
      end

      # How run.detached's via reads in the header (owner-approved wording).
      ROUTES = { "command" => "wf detach", "key" => "Ctrl-\\" }.freeze

      def question(store, q)
        return unless q

        status = if q[:delivered] then :delivered
                 elsif q[:answer_ref] then :answered
                 else :open
                 end
        Question.new(step: q[:step], role: q[:role], text: Views.blob_text(store, q[:text_ref]).to_s,
                     answer: q[:answer_ref] && Views.blob_text(store, q[:answer_ref]).to_s, status: status, seq: q[:seq],
                     options: q[:options], picked: Views.picked(q), via: q[:via])
      end

      # The question's row, under the step rows (an open question is always
      # the current step's, the last row), as `wf show` and the TUI show it;
      # its options, numbered, under it (lines, not rows the TUI selects).
      def question_rows(q)
        return [] unless q

        ["    asked: #{Inbox.first_line(q.text)}#{"  #{q.status}" unless q.status == :open}" \
         "#{"  picked: #{q.picked}" if q.picked}#{"  via #{Views.via(q.via)}" if q.via}",
         *Views.option_lines(q.options.to_a).map { |l| "      #{l}" }]
      end

      # The question, its options and its answer, as the TUI's pager shows them;
      # with a pick, what was picked and the note, if any; through a hook, which
      # hook, who and the remote item.
      def question_text(q)
        options = Views.option_lines(q.options.to_a).map { |l| "  #{l}\n" }.join
        text = "#{q.role} asked (##{q.seq}):\n#{q.text.chomp}\n#{options}"
        return text unless q.answer

        "#{text}#{answer_text(q)}#{via_line(q.via)}"
      end

      def via_line(via)
        return "" unless via

        "Answered via #{via[:hook]} by #{via[:author]}#{": #{via[:url]}" if via[:url]}\n"
      end

      def answer_text(q)
        return "\nThe owner's answer:\n#{q.answer.chomp}\n" unless q.picked

        text = "\nThe owner picked: #{q.picked}\n"
        return "#{text}The owner's answer:\n#{q.answer.chomp}\n" if q.picked == "other"

        q.answer.strip.empty? ? text : "#{text}Their note:\n#{q.answer.chomp}\n"
      end

      # A running run whose lock no runner holds is stale.
      def live?(store, run, s) = Views.live_runs(store, [[run, s, nil]]).include?(run)

      def steps(events, s, now)
        runner = events.select { |e| e["author"] == Projection::RUNNER }
        by_id = events.to_h { |e| [e["id"], e] }
        pinned = runner.select { |e| e["type"] == "script.pinned" }.map { |e| e["payload"] }
        # The fold's: a payload's own via is anyone's word.
        via = [*s.completed, s.report].compact.to_h { |c| [c["id"], c["via"]] }
        entered = events.each_index.select { |i| events[i]["author"] == Projection::RUNNER && events[i]["type"] == "step.entered" }
        rows = entered.each_with_index.map do |i, k|
          e = events[i]
          p = e["payload"]
          nxt = entered[k + 1] && events[entered[k + 1]]
          span = events[(i + 1)...(entered[k + 1] || events.size)].select { |x| x["author"] == Projection::RUNNER }
          cleaning = span.find { |x| x["type"].start_with?("cleanup.") }
          stop = nxt || cleaning || span.find { |x| x["type"] == "run.ended" }
          report = if nxt
                     cause = by_id[nxt.dig("payload", "cause_ref")]
                     cause["payload"] if cause && cause["type"] == "step.reported"
                   elsif s.report
                     s.report
                   end
          answer = nxt ? nxt.dig("payload", "cause_ref") : s.report&.fetch("id")
          by, human = performer(p, span, s, pinned)
          # A step paused in place (cycle daemon D4) is still open.
          outcome = report&.fetch("exit", nil) ||
                    ("open" if nxt.nil? && !cleaning && (s.running? || s.state == :paused) && p["to"] != DONE)
          Step.new(step: p["to"], by: by, human: human, trigger: p["trigger"], outcome: outcome,
                   duration: seconds(e["ts"], stop ? stop["ts"] : now), ref: report&.fetch("text_ref", nil),
                   commit: commit(span), fallback: !p["fallback"].nil?, via: via[answer])
        end
        [*rows, cleanup_row(runner, s, now)].compact
      end

      # The run's latest cleanup, as a script step's row: trigger is how the
      # run ended, outcome done, failed, or open while it runs. A resumed run
      # that went on working after one has its cleanup still to come.
      def cleanup_row(runner, s, now)
        i = runner.rindex { |x| x["type"].start_with?("cleanup.") } or return
        return if runner[i..].any? { |x| Executors::Cleanup::WORK.include?(x["type"]) }

        last = runner[i]
        # Its cleanup.started, when there was one: a refused script has none.
        before = runner[0...i].rindex { |x| x["type"].start_with?("cleanup.") }
        first = before && runner[before]["type"] == "cleanup.started" ? runner[before] : last
        ended = last["payload"] if last["type"] == "cleanup.ended"
        outcome = if ended then ended["ok"] ? DONE : "failed"
                  elsif s.running? then "open"
                  end
        Step.new(step: Executors::Cleanup::STEP, by: "script #{last.dig("payload", "script")}",
                 human: false, trigger: runner.reverse.find { |x| x["type"] == "run.ended" }&.dig("payload", "cause"),
                 outcome: outcome, duration: seconds(first["ts"], ended ? last["ts"] : now), ref: ended&.fetch("stdout_ref", nil),
                 commit: nil, fallback: false)
      end

      def commit(span)
        notes = span.select { |x| x["type"] == "step.commit" }.map { |x| x["payload"] }
        (notes.find { |n| n["at"] == "reported" } || notes.first)&.fetch("commit", nil)
      end

      def performer(entered, span, s, pinned)
        started = span.find { |x| x["type"] == "script.started" }&.dig("payload")
        escalated = span.find { |x| x["type"] == "step.escalated" }
        return ["script", false] if entered["script"] == true && !started && !escalated

        role = span.find { |x| x["type"] == "turn.started" }&.dig("payload", "role")
        if started
          paths = Array(started["pins"]).map { |f| f["path"] }
          name = pinned.find { |x| Array(x["files"]).map { |f| f["path"] } == paths && !paths.empty? }&.fetch("script", nil)
          script = name || started["command"]
          # fallback: the script handed the step to its agent (cycle hardening-and-promotion 02).
          return ["#{role || escalated.dig("payload", "to")}, after #{script} escalated", false] if escalated

          return ["script #{script}", false]
        end
        return [nil, false] unless role
        return ["human #{role}", true] if s.principals.key?(role)

        [role, false]
      end

      def seconds(from, to)
        to = Time.iso8601(to) if to.is_a?(String)
        [(to - Time.iso8601(from)).to_i, 0].max
      end

      def tail_event(e, now)
        Event.new(seq: e["seq"], age: seconds(e["ts"], now), type: e["type"], author: e["author"],
                  summary: summary(e["payload"]))
      end

      # The payload on one line: key=value for each non-nil field, blob refs
      # cut to their first SHORT characters, long or multi-line text cut.
      def summary(payload)
        (payload || {}).filter_map do |k, v|
          next if v.nil?

          "#{k}=#{value(v)}"
        end.join(" ")
      end

      def value(v)
        return v[0, SHORT] if v.is_a?(String) && v.match?(REF)

        text = v.is_a?(String) ? v : JSON.generate(v)
        head = text.lines.first.to_s.chomp
        head.length > SUMMARY_VALUE || head != text ? "#{head[0, SUMMARY_VALUE]}…" : head
      end

      # Every blob ref in a run's log: any *_ref field holding a sha, at any
      # depth. Step rows' refs are among them.
      def refs(events)
        found = []
        walk = lambda do |v|
          case v
          when Hash then v.each { |k, x| x.is_a?(String) && k.end_with?("_ref") && x.match?(REF) ? found << x : walk.(x) }
          when Array then v.each(&walk)
          end
        end
        events.each { |e| walk.(e["payload"]) }
        found.uniq
      end

      # The one ref in the log that starts with prefix.
      def find_ref(events, prefix, run:)
        unless prefix.match?(/\A[0-9a-f]{#{MIN_PREFIX},64}\z/)
          raise RefError, "wf: a ref is at least #{MIN_PREFIX} hex characters of a blob sha (got #{prefix.inspect})"
        end

        matches = refs(events).select { |r| r.start_with?(prefix) }
        raise RefError, "wf: no ref #{prefix} in run #{run}" if matches.empty?
        if matches.size > 1
          raise RefError, "wf: #{prefix} is ambiguous in run #{run} (#{matches.map { |m| m[0, SHORT] }.join(", ")})"
        end

        matches.first
      end

      def render(view)
        sections = [header_lines(view.header)]
        sections << ["steps", *step_rows(view.steps), *question_rows(view.question)] unless view.steps.empty?
        sections.concat(sections_after_steps(view))
        sections.map { |s| s.map { |l| "#{l.rstrip}\n" }.join }.join("\n")
      end

      # The header block, as `wf show` prints it and the TUI shows it.
      def header_lines(h)
        lines = ["run:      #{h.run} (workflow #{h.workflow})",
                 "state:    #{h.state}#{" (no runner holds this run)" if h.state == :stale}#{paused_suffix(h.paused)}" \
                 "#{"  [in a terminal]" if h.terminal}",
                 "step:     #{h.step}",
                 "turns:    #{h.turns}"]
        lines.insert(2, "not resumed: #{h.not_resumed}") if h.not_resumed
        lines << "inputs:   #{h.inputs.map { |k, v| "#{k}=#{v}" }.join(" ")}" if h.inputs && !h.inputs.empty?
        if (w = h.worktree)
          lines << "worktree: #{w[:path]} (#{w[:branch]} from #{w[:base]} at #{w[:head].to_s[0, SHORT]})"
        end
        lines << "blocked:  #{Views.blocked(h.blocked_reason, h.halt_message)}" if h.blocked_reason
        lines << "resumed:  #{h.resumed}×" if h.resumed
        lines << detached_line(h.detached) if h.detached
        lines << h.asked if h.asked
        if (d = h.dismissed)
          lines << "dismissed: ##{d[:seq]} #{Views.age(d[:age])} ago#{"  #{d[:note]}" unless d[:note].empty?}"
        end
        lines
      end

      def detached_line(d)
        stamp = Time.iso8601(d[:at]).getlocal.strftime("%Y-%m-%d %H:%M")
        "detached: #{stamp} to the daemon (via #{ROUTES.fetch(d[:via], d[:via])})"
      end

      def paused_suffix(p) = p ? " #{Inbox.paused_text(p[:at], p[:why], p[:waiting])}" : ""

      def dismissed(store, events, s, now)
        return unless (d = s.dismissed)

        ts = events.find { |e| e["seq"] == d[:seq] }["ts"]
        note = d[:note_ref].to_s.empty? ? "" : store.blob(d[:note_ref]).lines.first.to_s.chomp
        { seq: d[:seq], age: [(now - Time.iso8601(ts)).to_i, 0].max, note: note }
      rescue Store::Error
        { seq: d[:seq], age: 0, note: "(blob #{d[:note_ref]} missing)" }
      end

      # One line per step row, in order, indented two spaces (the TUI marks
      # the selected one in the indent).
      def step_rows(steps)
        table(steps.map do |r|
          outcome = "#{r.outcome || "-"}#{"  via #{Views.via(r.via)}" if r.via}"
          [r.step, r.by || "-", r.trigger || "-", outcome, Views.age(r.duration), r.ref ? r.ref[0, SHORT] : "-",
           r.commit ? "at #{r.commit[0, COMMIT]}" : ""]
        end)
      end

      # Sessions, anomalies and the event tail: each a titled section, only
      # when it has rows.
      def sections_after_steps(view)
        sections = []
        unless view.sessions.empty?
          sections << ["sessions", *table(view.sessions.map do |x|
            [x.role, x.mux, "window #{x.window || "-"}", "pane #{x.pane || "-"}", x.status || "-"]
          end)]
        end
        unless view.anomalies.empty?
          sections << ["anomalies", *view.anomalies.map { |a| "  ##{a[:seq]} #{a[:type]} by #{a[:author]}: #{a[:reason]}" }]
        end
        unless view.tail.empty?
          sections << ["events (last #{view.tail.size})", *table(view.tail.map do |e|
            ["##{e.seq}", Views.age(e.age), e.type, e.author, e.summary]
          end)]
        end
        sections
      end

      # Rows as indented, left-aligned columns two spaces apart.
      def table(rows)
        widths = rows.transpose.map { |col| col.map { |c| c.to_s.length }.max }
        rows.map { |r| "  #{r.each_with_index.map { |c, i| c.to_s.ljust(widths[i]) }.join("  ")}" }
      end
    end
  end
end

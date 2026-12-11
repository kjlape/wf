# frozen_string_literal: true

require "fileutils"
require "open3"

# Runs one acceptance directory with the fake adapter, the fake clock and the
# run id "r-0001", then normalizes the log for comparison.
class AcceptanceRun
  RUN = "r-0001"
  DROPPED = %w[ts id host pid runner_version].freeze

  attr_reader :dir, :tmp, :rc, :store, :adapter, :definition, :script, :owner, :clock, :owner_key
  # Set in the block given to #call: the source the resumed runner's workflow
  # is loaded from instead of the bound one (to make it diverge).
  attr_accessor :resume_source
  # false leaves the run stopped (stale) instead of resuming it, for a test
  # that resumes it some other way (wf resume).
  attr_accessor :resume_after_stop
  # Called after the runner dies and before the resume, with the acceptance
  # run: what happens to the agents while no runner listened.
  attr_accessor :before_resume
  # What both runners read for a stop request (Daemon::StopFlag); nil, the
  # default, never stops (cycle daemon 06).
  attr_accessor :stop_check
  # What the first runner reads for a detach request (DetachSignal); nil, the
  # default, never detaches (cycle detach). A resumed runner is the daemon's.
  attr_accessor :detach_check
  # true resumes as the daemon's recovery does (Runner#resume(recover: true),
  # cycle daemon 08).
  attr_accessor :recover
  # true builds both runners as wf run and wf resume do in a terminal
  # (Runner terminal:), false as a daemon child; nil, the default, says neither.
  attr_accessor :terminal
  # Runner key:, whether that terminal's Ctrl-\ is trapped.
  attr_accessor :key

  # Raised after the event script.yml's stop_after: names is in the log. It is
  # not a StandardError, so the runner cannot rescue it: the run is left with
  # no run.ended, as if its process had died. Runner events are caught as the
  # store appends them; an agent's report goes through its own store, so it is
  # caught on the next clock tick, before the adapter plays another action.
  class Stopped < Exception; end # rubocop:disable Lint/InheritException

  class Stopper
    def initialize(stop) = @stop = stop

    def check(events)
      return unless @stop && events.any? { |e| matches?(e) }

      @stop = nil
      raise Stopped
    end

    private

    def matches?(event)
      p = event["payload"]
      event["type"] == @stop["type"] && @stop.except("type").all? { |k, v| p[k].to_s == v.to_s }
    end
  end

  class StoppingStore < Wf::Store
    def initialize(root, clock:, stopper:)
      super(root, clock: clock)
      @stopper = stopper
    end

    def append(run, type:, author:, payload:, signer: nil)
      super.tap { @stopper.check(events(run)) }
    end
  end

  # scripted_owner: false drops the script's owner: entries, so the run waits
  # at each owner step for someone else (the TUI) to answer.
  def initialize(dir, tmp, scripted_owner: true)
    @dir = dir
    @tmp = tmp
    @script = YAML.load_file(File.join(dir, "script.yml"))
    @scripted_owner = scripted_owner
    @script.delete("owner") unless scripted_owner
  end

  # A deterministic git repository (one commit holding workflow.rb), so ATs
  # that opt into worktrees have a repository to branch from.
  GIT_ENV = {
    "GIT_AUTHOR_NAME" => "wf-at", "GIT_AUTHOR_EMAIL" => "wf-at@example.invalid",
    "GIT_COMMITTER_NAME" => "wf-at", "GIT_COMMITTER_EMAIL" => "wf-at@example.invalid",
    "GIT_AUTHOR_DATE" => "2026-11-16T22:00:00Z", "GIT_COMMITTER_DATE" => "2026-11-16T22:00:00Z",
    "GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_NOSYSTEM" => "1"
  }.freeze

  def git(*args)
    out, err, st = Open3.capture3(GIT_ENV, "git", "-C", tmp, *args)
    raise "git #{args.join(" ")}: #{err}" unless st.success?

    out
  end

  # Files in an AT directory that describe the test rather than the repo.
  META = %w[script.yml expected_events.yml expected_projection.yml NOTES.md].freeze

  # The block, if any, runs just before the runner starts, with the run set
  # up: it can hook clock ticks or read owner_key.
  def call
    Dir.children(dir).reject { |f| META.include?(f) }.each do |f|
      FileUtils.cp_r(File.join(dir, f), tmp, preserve: true)
    end
    git("init", "--quiet", "--initial-branch=main")
    git("add", "-A")
    git("commit", "--quiet", "-m", "workflow")
    trust = @trust = Wf::Trust.new(File.join(tmp, "trust"))
    trust.trust!(Wf::Bundle.read(File.join(tmp, "workflow.rb")).digest)
    clock = @clock = Wf::FakeClock.new
    stopper = Stopper.new(script["stop_after"])
    @store = if script["stop_after"]
               StoppingStore.new(File.join(tmp, ".wf"), clock: clock, stopper: stopper)
             else
               Wf::Store.new(File.join(tmp, ".wf"), clock: clock)
             end
    @definition = Wf::Loader.load_file(File.join(tmp, "workflow.rb"), trust: trust)
    post = lambda do |env, exit_name, text|
      Wf::WritePath.new(env: env, clock: clock)
                   .call(["step.reported", "exit=#{exit_name}", text], out: StringIO.new, err: StringIO.new)
    end
    ask = lambda do |env, text, options|
      argv = [*options.flat_map { |o| ["--option", o] }, text]
      Wf::WritePath.new(env: env, clock: clock).ask(argv, out: StringIO.new, err: StringIO.new)
    end
    @adapter = Wf::Adapters::Fake.new(script, clock: clock, post: post, ask: ask)
    clock.on_tick { stopper.check(store.events(RUN)) } if script["stop_after"]
    # The owner's key lives in the test's own user-level state directory.
    owner_env = { "WF_STATE_DIR" => store.root, "XDG_STATE_HOME" => File.join(tmp, "state") }
    owner_key = @owner_key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(owner_env))
    answer = lambda do |exit_name, text|
      Wf::Answer.new(env: owner_env, cwd: tmp, clock: clock).call([exit_name, text], out: StringIO.new, err: StringIO.new)
    end
    reply = lambda do |text, pick = nil|
      Wf::Actions::Reply.call(store: Wf::Store.new(store.root, clock: clock), run: RUN, text: text, key: owner_key,
                              pick: pick)
    end
    @owner = @scripted_owner && FakeOwner.new(script["owner"], clock: clock, events: -> { store.events(RUN) },
                                              answer: answer, reply: reply)
    run = script.fetch("run")
    yield self if block_given?
    runner = Wf::Runner.new(store: store, definition: definition, workflow: definition.workflow(run.fetch("workflow")),
                            adapter: adapter, clock: clock, invocation_dir: tmp,
                            wf_bin_dir: Wf::CLI::BIN_DIR, env: { "PATH" => ENV.fetch("PATH") }, log: log,
                            owner_key: owner_key, stop_check: stop_check, detach_check: detach_check, terminal: terminal,
                            key: key == true)
    begin
      @rc = store.claim_run(Wf::SequenceIds.new([RUN])) { |id| runner.start(run.fetch("request"), run: id) }
    rescue Stopped
      @rc = resume(trust, run, owner_key) unless resume_after_stop == false
    end
    self
  end

  def events = store.events(RUN)

  # What the runners said (their `wf: ...` lines), start and resume alike.
  def log = @log ||= StringIO.new

  # Resumes the run again, as wf resume would (a paused run, after its stop
  # request is cleared). Returns the resumed runner's exit code.
  def resume_again = @rc = resume(@trust, script.fetch("run"), owner_key)

  # A new runner over the same store, clock and adapter takes the dead
  # runner's run: what `wf resume` does after its checks.
  def resume(trust, run, owner_key)
    definition = resume_source ? Wf::Loader.load_source(resume_source.b, trust: trust.tap { |t| t.trust!(Wf::Loader.digest(resume_source)) }) : @definition
    plain = Wf::Store.new(store.root, clock: clock)
    # The agents go on working while no runner listens: stale_ticks: N plays N
    # polls of the fake adapter (a post then is refused, the run is not live).
    script.fetch("stale_ticks", 0).times { clock.sleep(1) }
    before_resume&.call(self)
    runner = Wf::Runner.new(store: plain, definition: definition, workflow: definition.workflow(run.fetch("workflow")),
                            adapter: adapter, clock: clock, invocation_dir: tmp,
                            wf_bin_dir: Wf::CLI::BIN_DIR, env: { "PATH" => ENV.fetch("PATH") }, log: log,
                            owner_key: owner_key, stop_check: stop_check, terminal: terminal, key: key == true)
    @resumed = runner
    plain.hold_run(RUN) { runner.resume(run: RUN, recover: recover == true) }
  end

  def normalized_events
    events.map do |e|
      { "type" => e["type"], "author" => scrub(e["author"]), "payload" => normalize_payload(e["payload"]) }
    end
  end

  def normalized_projection
    h = Wf::Signatures.project(events).to_h
    h[:result] = store.blob(h[:result]) if h[:result]
    deep_stringify(h)
  end

  private

  def normalize_payload(payload)
    payload.each_with_object({}) do |(k, v), out|
      next if DROPPED.include?(k)

      if k == "cause_ref"
        out[k] = v && "##{v.split(":").last}"
      elsif k.end_with?("_ref")
        out[k.delete_suffix("_ref")] = scrub(store.blob(v))
      else
        out[k] = scrub(v)
      end
    end
  end

  def scrub(v)
    return v unless v.is_a?(String)

    v.gsub(RUN, "RUN").gsub(tmp, "TESTDIR")
  end

  def deep_stringify(v)
    case v
    when Hash then v.to_h { |k, x| [k.to_s, deep_stringify(x)] }
    when Array then v.map { |x| deep_stringify(x) }
    when Symbol then v.to_s
    when String then scrub(v)
    else v
    end
  end
end

# Plays the owner: no tab and no adapter call. On each tick it watches the
# log, and when an owner turn opens it queues the next on_turn entry, then
# plays one action per tick, like a fake agent.
#
#   owner:
#     on_turn:
#       - [ {wait: 2}, {post: {as: owner, exit: changes, text: "..."}} ]
#     on_question:   # played when an agent's question.asked lands, through Actions::Reply
#       - [ {wait: 1}, {reply: {text: "Spaces."}} ]
#       - [ {reply: {pick: 2, text: "and fix .editorconfig"}} ]   # pick: a number or a label; text: the note
class FakeOwner
  attr_reader :results, :reply_results

  def initialize(script, clock:, events:, answer:, reply: nil)
    @entries = Array(script && script["on_turn"]).map { |e| Array(e) }
    @questions = Array(script && script["on_question"]).map { |e| Array(e) }
    @events = events
    @answer = answer
    @reply = reply
    @queue = []
    @turns = 0
    @asked = 0
    @results = []
    @reply_results = []
    clock.on_tick { tick }
  end

  def unplayed = @queue.size + @entries.sum(&:size) + @questions.sum(&:size)

  private

  def tick
    events = @events.call
    turns = events.count { |e| e["type"] == "turn.started" && e["author"] == "runner" && e.dig("payload", "role") == "owner" }
    if turns > @turns
      @turns = turns
      entry = @entries.shift or raise "fake owner: owner turn #{turns} opened but the script has no on_turn entry for it"
      @queue.concat(entry)
    end
    asked = events.count { |e| e["type"] == "question.asked" }
    if asked > @asked
      @asked = asked
      entry = @questions.shift or raise "fake owner: question #{asked} was asked but the script has no on_question entry for it"
      @queue.concat(entry)
    end
    action = @queue.shift or return
    key, value = action.first
    case key
    when "wait" then @queue.unshift({ "wait" => value - 1 }) if value > 1
    when "post"
      raise "fake owner: post as #{value["as"].inspect}; only as: owner is supported" unless value["as"] == "owner"

      @results << @answer.call(value.fetch("exit").to_s, value.fetch("text", "").to_s)
    when "reply"
      result = @reply.call(value.fetch("text", "").to_s, value["pick"])
      @reply_results << (result.is_a?(Wf::Actions::Reply::Ok) ? 0 : result.code)
    else raise "fake owner: unknown action #{key.inspect}"
    end
  end
end

# Plays an inline fake-adapter script against an inline workflow.
module PlayScript
  # files: { "bin/x" => "#!/bin/sh\n..." } are added to the test repo; files
  # under bin/ are made executable.
  def play(script = {}, workflow: WfTestHelpers::HELLO, files: {}, **rest)
    script = script.merge(rest.transform_keys(&:to_s))
    with_tmp do |tmp|
      dir = File.join(tmp, "at")
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "workflow.rb"), workflow)
      files.each do |path, text|
        file = File.join(dir, path)
        FileUtils.mkdir_p(File.dirname(file))
        File.write(file, text)
        File.chmod(0o755, file) if path.start_with?("bin/")
      end
      File.write(File.join(dir, "script.yml"),
                 JSON.parse(JSON.generate({ "run" => { "workflow" => "fix", "request" => "do it" } }.merge(script))).to_yaml)
      work = File.join(tmp, "work")
      FileUtils.mkdir_p(File.join(work, "sub")) # an existing relative cwd for the callable test
      at = AcceptanceRun.new(dir, work).call
      yield at, at.normalized_events
    end
  end

  def types(events) = events.map { |e| e["type"] }

  def turn_with(*actions) = [{ "status" => "busy" }, *actions, { "status" => "idle" }]
end

# Assertions shared by the acceptance test and anything else that compares a
# run's normalized events with an expected_events.yml.
module CheckEvents
  def check_events(at, expected)
    actual = at.normalized_events
    expected.each_with_index do |exp, i|
      act = actual[i] || flunk("missing event ##{i + 1} #{exp["type"]}; got:\n#{dump(actual)}")
      where = "event ##{i + 1} (#{exp["type"]})"
      assert_equal exp["type"], act["type"], "#{where}: type\n#{dump(actual)}"
      assert_equal exp.fetch("author", "runner"), act["author"], "#{where}: author"
      act_payload = act["payload"].dup
      exp_payload = resolve_any(exp["payload"], act_payload)
      includes = exp_payload.delete("prompt_includes")
      excludes = exp_payload.delete("prompt_excludes")
      if includes || excludes
        prompt = act_payload.delete("prompt").to_s
        includes&.each { |piece| assert_includes prompt, piece, "#{where}: prompt" }
        excludes&.each { |piece| refute_includes prompt, piece, "#{where}: prompt" }
      end
      assert_equal exp_payload, act_payload, "#{where}: payload"
    end
    assert_equal expected.size, actual.size, "event count\n#{dump(actual)}"
  end

  # An expected value "ANY" matches any non-null actual value.
  def resolve_any(expected, actual)
    case expected
    when "ANY" then actual.nil? ? expected : actual
    when Hash then expected.to_h { |k, v| [k, resolve_any(v, actual.is_a?(Hash) ? actual[k] : nil)] }
    when Array then expected.each_with_index.map { |v, i| resolve_any(v, actual.is_a?(Array) ? actual[i] : nil) }
    else expected
    end
  end

  def dump(events) = events.each_with_index.map { |e, i| "  #{i + 1} #{e["type"]} #{e["author"]} #{e["payload"]}" }.join("\n")
end

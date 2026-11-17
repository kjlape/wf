# frozen_string_literal: true

require "fileutils"
require "open3"

# Runs one acceptance directory with the fake adapter, the fake clock and the
# run id "r-0001", then normalizes the log for comparison.
class AcceptanceRun
  RUN = "r-0001"
  DROPPED = %w[ts id host pid runner_version].freeze

  attr_reader :dir, :tmp, :rc, :store, :adapter, :definition, :script, :owner

  def initialize(dir, tmp)
    @dir = dir
    @tmp = tmp
    @script = YAML.load_file(File.join(dir, "script.yml"))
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

  def call
    Dir.children(dir).reject { |f| META.include?(f) }.each do |f|
      FileUtils.cp_r(File.join(dir, f), tmp, preserve: true)
    end
    git("init", "--quiet", "--initial-branch=main")
    git("add", "-A")
    git("commit", "--quiet", "-m", "workflow")
    trust = Wf::Trust.new(File.join(tmp, "trust"))
    trust.trust!(Wf::Loader.digest(File.binread(File.join(tmp, "workflow.rb"))))
    clock = Wf::FakeClock.new
    @store = Wf::Store.new(File.join(tmp, ".wf"), clock: clock)
    @definition = Wf::Loader.load_file(File.join(tmp, "workflow.rb"), trust: trust)
    post = lambda do |env, exit_name, text|
      Wf::WritePath.new(env: env, clock: clock)
                   .call(["step.reported", "exit=#{exit_name}", text], out: StringIO.new, err: StringIO.new)
    end
    @adapter = Wf::Adapters::Fake.new(script, clock: clock, post: post)
    # The owner's key lives in the test's own user-level state directory.
    owner_env = { "WF_STATE_DIR" => store.root, "XDG_STATE_HOME" => File.join(tmp, "state") }
    owner_key = Wf::OwnerKey.init!(Wf::OwnerKey.dir(owner_env))
    answer = lambda do |exit_name, text|
      Wf::Answer.new(env: owner_env, cwd: tmp, clock: clock).call([exit_name, text], out: StringIO.new, err: StringIO.new)
    end
    @owner = FakeOwner.new(script["owner"], clock: clock, events: -> { store.events(RUN) }, answer: answer)
    run = script.fetch("run")
    runner = Wf::Runner.new(store: store, definition: definition, workflow: definition.workflow(run.fetch("workflow")),
                            adapter: adapter, clock: clock, ids: Wf::SequenceIds.new([RUN]), invocation_dir: tmp,
                            wf_bin_dir: Wf::CLI::BIN_DIR, env: { "PATH" => ENV.fetch("PATH") }, log: StringIO.new,
                            owner_key: owner_key)
    @rc = store.with_run_lock { runner.start(run.fetch("request")) }
    self
  end

  def events = store.events(RUN)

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
class FakeOwner
  attr_reader :results

  def initialize(script, clock:, events:, answer:)
    @entries = Array(script && script["on_turn"]).map { |e| Array(e) }
    @events = events
    @answer = answer
    @queue = []
    @turns = 0
    @results = []
    clock.on_tick { tick }
  end

  def unplayed = @queue.size + @entries.sum(&:size)

  private

  def tick
    turns = @events.call.count { |e| e["type"] == "turn.started" && e["author"] == "runner" && e.dig("payload", "role") == "owner" }
    if turns > @turns
      @turns = turns
      entry = @entries.shift or raise "fake owner: owner turn #{turns} opened but the script has no on_turn entry for it"
      @queue.concat(entry)
    end
    action = @queue.shift or return
    key, value = action.first
    case key
    when "wait" then @queue.unshift({ "wait" => value - 1 }) if value > 1
    when "post"
      raise "fake owner: post as #{value["as"].inspect}; only as: owner is supported" unless value["as"] == "owner"

      @results << @answer.call(value.fetch("exit").to_s, value.fetch("text", "").to_s)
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

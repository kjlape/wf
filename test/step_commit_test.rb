# frozen_string_literal: true

require "test_helper"
require "support/acceptance"

# Every step in a run with a worktree records the branch's commit, and the
# base it is reviewed against, when it starts and when it reports (cycle
# hardening-and-promotion 01). A script gets both in its JSON.
class StepCommitTest < Minitest::Test
  include WfTestHelpers

  SOURCE = <<~RUBY
    worktree
    agent :dev, launch: "claude"
    script :check, run: "bin/check"

    workflow :fix do
      step :build, by: :dev, prompt: "Implement the request."
      step :verify, by: :check
    end
  RUBY

  CHECK = "#!/bin/sh\ncat > \"$WF_STATE_DIR/check-input.json\"\n"

  def run_git(dir, *args)
    out, err, st = Open3.capture3(AcceptanceRun::GIT_ENV, "git", "-C", dir, *args)
    raise err unless st.success?

    out
  end

  def play(source: SOURCE, worktree: true)
    with_tmp do |dir|
      FileUtils.mkdir_p(File.join(dir, "bin"))
      File.write(File.join(dir, "bin", "check"), CHECK)
      File.chmod(0o755, File.join(dir, "bin", "check"))
      source = source.sub("worktree\n", "") unless worktree
      run_git(dir, "init", "--quiet", "--initial-branch=main")
      run_git(dir, "add", "-A")
      run_git(dir, "commit", "--quiet", "-m", "init")
      base = run_git(dir, "rev-parse", "HEAD").strip
      definition, = trusted_definition(dir, source)
      clock = Wf::FakeClock.new
      store = Wf::Store.new(File.join(dir, ".wf"), clock: clock)
      post = lambda do |env, exit_name, text|
        Wf::WritePath.new(env: env, clock: clock)
                     .call(["step.reported", "exit=#{exit_name}", text], out: StringIO.new, err: StringIO.new)
      end
      build = [{ "write" => { "path" => "x.txt", "text" => "x\n" } }, { "commit" => "add x" },
               { "post" => { "exit" => "done", "text" => "built" } }]
      adapter = Wf::Adapters::Fake.new({ "on_prompt" => [build] }, clock: clock, post: post)
      r = Wf::Runner.new(store: store, definition: definition, workflow: definition.workflow(:fix), adapter: adapter,
                         clock: clock, invocation_dir: dir, wf_bin_dir: "/wf",
                         env: { "PATH" => ENV.fetch("PATH") }, log: StringIO.new)
      rc = store.claim_run(Wf::SequenceIds.new(["r-0001"])) { |id| r.start("x", run: id) }
      yield rc, store, base, dir
    end
  end

  def notes(store) = store.events("r-0001").select { |e| e["type"] == "step.commit" }.map { |e| e["payload"] }

  def test_each_step_notes_its_commit_and_base_when_it_starts_and_reports
    play do |rc, store, base, dir|
      assert_equal 0, rc
      built = run_git(dir, "rev-parse", "wf/r-0001").strip
      refute_equal base, built
      assert_equal [{ "step" => "build", "at" => "entered", "commit" => base, "base" => base },
                    { "step" => "build", "at" => "reported", "commit" => built, "base" => base },
                    { "step" => "verify", "at" => "entered", "commit" => built, "base" => base },
                    { "step" => "verify", "at" => "reported", "commit" => built, "base" => base }], notes(store)
      assert_empty Wf::Signatures.project(store.events("r-0001")).anomalies
    end
  end

  def test_a_script_gets_commit_and_base_in_its_json
    play do |_rc, store, base, dir|
      input = JSON.parse(File.read(File.join(store.root, "check-input.json")))
      assert_equal run_git(dir, "rev-parse", "wf/r-0001").strip, input["commit"]
      assert_equal base, input["base"]
    end
  end

  def test_wf_show_prints_each_steps_commit
    play do |_rc, store, base, dir|
      built = run_git(dir, "rev-parse", "wf/r-0001").strip
      view = Wf::Views::Run.build(store, run: "r-0001", now: Time.now)
      assert_equal [built, built, nil], view.steps.map(&:commit)
      rows = Wf::Views::Run.step_rows(view.steps)
      assert_match(/\A  build .*at #{built[0, 7]}\z/, rows[0])
      assert_match(/\A  verify .*at #{built[0, 7]}\z/, rows[1])
      refute_match(/ at /, rows[2])
      refute_nil base
    end
  end

  def test_without_a_worktree_nothing_is_noted
    play(worktree: false) do |rc, store|
      assert_equal 0, rc
      assert_empty notes(store)
      input = JSON.parse(File.read(File.join(store.root, "check-input.json")))
      refute input.key?("commit")
      refute input.key?("base")
    end
  end
end

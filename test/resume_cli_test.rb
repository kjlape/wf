# frozen_string_literal: true

require "test_helper"
require "support/acceptance"

# `wf resume <run>`: the refusals (each writes no event) and the happy path.
class ResumeCLITest < Minitest::Test
  include WfTestHelpers

  WORKFLOW = <<~RUBY
    agent :dev, launch: "claude"
    agent :reviewer, launch: "claude"

    workflow :fix do
      step :build, by: :dev, prompt: "Implement the request."
      step :review, by: :reviewer, prompt: "Review the change."
    end
  RUBY
  ROLES = {
    "dev" => { "status_after_launch" => "idle",
               "on_prompt" => [[{ "status" => "busy" }, { "post" => { "exit" => "done", "text" => "built" } },
                                { "status" => "idle" }]] },
    "reviewer" => { "status_after_launch" => "idle",
                    "on_prompt" => [[{ "status" => "busy" }, { "post" => { "exit" => "done", "text" => "fine" } },
                                     { "status" => "idle" }]] }
  }.freeze

  # A run the runner left (stopped when stop_after: names an event); yields
  # the acceptance run, a CLI env and the digest of the workflow.
  def stale(stop_after: { "type" => "step.reported", "step" => "build" }, roles: ROLES)
    with_tmp do |tmp|
      dir = File.join(tmp, "at")
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "workflow.rb"), WORKFLOW)
      File.write(File.join(dir, "script.yml"),
                 { "run" => { "workflow" => "fix", "request" => "do it" }, "stop_after" => stop_after,
                   "roles" => roles }.to_yaml)
      work = File.join(tmp, "work")
      FileUtils.mkdir_p(work)
      at = AcceptanceRun.new(dir, work).call { |a| a.resume_after_stop = false }
      env = { "WF_STATE_DIR" => at.store.root, "XDG_STATE_HOME" => File.join(tmp, "state"),
              "PATH" => ENV.fetch("PATH") }
      digest = Wf::Loader.digest(WORKFLOW)
      Wf::Trust.from_env(env).trust!(digest)
      yield at, env, work, digest
    end
  end

  def resume(at, env, cwd, *args)
    out = StringIO.new
    err = StringIO.new
    code = Wf::CLI.start(["resume", *args], env: env, cwd: cwd, stdin: StringIO.new, out: out, err: err,
                                                 clock: at.clock, adapter: at.adapter)
    [code, out.string, err.string]
  end

  def test_resumes_a_stale_run_and_delivers_it
    stale do |at, env, work|
      before = at.events.size
      code, _out, err = resume(at, env, work, AcceptanceRun::RUN)
      assert_equal 0, code, err
      assert_match(/run r-0001 resumed: workflow fix, 0 steps from the log; wf detach r-0001 moves it to the daemon\n/, err)
      assert_equal "done", Wf::Signatures.project(at.events).state.to_s
      assert_equal "resume", at.events[before]["payload"]["cause"]
      assert_equal 1, at.events.count { |e| e["type"] == "turn.started" && e["payload"]["role"] == "dev" }
    end
  end

  # A daemon child's resume (the resume op, recovery) says nothing of detach.
  def test_a_daemon_childs_resume_says_nothing_of_detach
    stale do |at, env, work|
      code, _out, err = resume(at, env.merge(Wf::Daemon::CHILD_MARK => "1"), work, AcceptanceRun::RUN)
      assert_equal 0, code, err
      assert_match(/run r-0001 resumed: workflow fix/, err)
      refute_includes err, "wf detach"
    end
  end

  def test_no_run_argument_is_a_usage_error
    stale do |at, env, work|
      code, _out, err = resume(at, env, work)
      assert_equal 64, code
      assert_match(/usage: wf resume <run>/, err)
    end
  end

  def test_an_unknown_run_is_refused
    stale do |at, env, work|
      before = at.events.size
      code, _out, err = resume(at, env, work, "r-nope")
      assert_equal 1, code
      assert_match(/no run r-nope in/, err)
      assert_equal before, at.events.size
    end
  end

  def test_a_live_run_is_refused
    stale do |at, env, work|
      before = at.events.size
      code, _out, err = at.store.hold_run(AcceptanceRun::RUN) { resume(at, env, work, AcceptanceRun::RUN) }
      assert_equal 1, code
      assert_match(/run r-0001 is live/, err)
      assert_equal before, at.events.size
    end
  end

  def test_an_ended_run_is_refused_and_says_why
    stale do |at, env, work|
      at.store.append(AcceptanceRun::RUN, type: "run.ended", author: "runner",
                                          payload: { "cause" => "blocked", "reason" => "no_result", "rc" => 1 })
      before = at.events.size
      code, _out, err = resume(at, env, work, AcceptanceRun::RUN)
      assert_equal 1, code
      assert_equal "run r-0001 ended blocked; only a stale or paused run can be resumed\n", err
      assert_equal before, at.events.size
    end
  end

  # Cycle daemon 06: a paused run is resumed as a stale one is, after its
  # run.resumed; while a stop is requested, nothing is resumed.
  def pause!(at)
    at.store.append(AcceptanceRun::RUN, type: "run.paused", author: "runner",
                                        payload: { "by" => "owner", "why" => "kernel update", "stop" => "s-0001",
                                                   "waiting" => nil })
  end

  def test_resumes_a_paused_run
    stale do |at, env, work|
      paused_seq = pause!(at)["seq"]
      before = at.events.size
      code, _out, err = resume(at, env, work, AcceptanceRun::RUN)
      assert_equal 0, code, err
      assert_match(/run r-0001 resumed after its pause \(kernel update\)/, err)
      assert_equal({ "by" => "owner", "paused_seq" => paused_seq }, at.events[before]["payload"])
      assert_equal "resume", at.events[before + 1]["payload"]["cause"]
      assert_equal "done", Wf::Signatures.project(at.events).state.to_s
    end
  end

  def test_a_stop_request_refuses_the_resume
    stale do |at, env, work|
      pause!(at)
      Wf::Daemon::StopFlag.new(env).write!(why: "kernel update")
      before = at.events.size
      code, _out, err = resume(at, env, work, AcceptanceRun::RUN)
      assert_equal 1, code
      assert_equal "wf: wf is stopping (kernel update); nothing new starts until wf daemon start\n", err
      assert_equal before, at.events.size
    end
  end

  def test_an_untrusted_bound_digest_is_refused_with_the_trust_line
    stale do |at, env, work, digest|
      File.delete(File.join(Wf::Trust.from_env(env).dir, digest))
      before = at.events.size
      code, _out, err = resume(at, env, work, AcceptanceRun::RUN)
      assert_equal 1, code
      assert_includes err, "wf trust #{digest}"
      assert_equal before, at.events.size
    end
  end

  def test_the_bound_source_runs_not_the_current_workflow_rb
    stale do |at, env, work|
      File.write(File.join(work, "workflow.rb"), "this is not ruby (((")
      code, _out, err = resume(at, env, work, AcceptanceRun::RUN)
      assert_equal 0, code, err
    end
  end

  # No refusal names an open step: a started script runs again.
  def test_a_started_script_step_is_resumed_not_refused
    wf = <<~RUBY
      agent :dev, launch: "claude"
      script :tests, run: "bin/test"

      workflow :fix do
        step :build, by: :dev, prompt: "Implement the request."
        step :verify, by: :tests
      end
    RUBY
    with_tmp do |tmp|
      dir = File.join(tmp, "at")
      FileUtils.mkdir_p(File.join(dir, "bin"))
      File.write(File.join(dir, "workflow.rb"), wf)
      File.write(File.join(dir, "bin", "test"), "#!/bin/sh\necho ok\n")
      File.chmod(0o755, File.join(dir, "bin", "test"))
      File.write(File.join(dir, "script.yml"),
                 { "run" => { "workflow" => "fix", "request" => "do it" }, "stop_after" => { "type" => "script.started" },
                   "roles" => ROLES }.to_yaml)
      work = File.join(tmp, "work")
      FileUtils.mkdir_p(work)
      at = AcceptanceRun.new(dir, work).call { |a| a.resume_after_stop = false }
      env = { "WF_STATE_DIR" => at.store.root, "XDG_STATE_HOME" => File.join(work, "state"), "PATH" => ENV.fetch("PATH") }
      Wf::Trust.from_env(env).trust!(Wf::Loader.digest(wf))
      code, _out, err = resume(at, env, work, AcceptanceRun::RUN)
      assert_equal 0, code, err
      assert_match(/step verify: the runner died while bin\/test ran; running it again/, err)
      assert_equal 2, at.events.count { |e| e["type"] == "script.started" }
    end
  end

  def test_a_missing_worktree_is_refused
    wf = "worktree\n#{WORKFLOW}"
    with_tmp do |tmp|
      dir = File.join(tmp, "at")
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "workflow.rb"), wf)
      File.write(File.join(dir, "script.yml"),
                 { "run" => { "workflow" => "fix", "request" => "do it" },
                   "stop_after" => { "type" => "step.reported", "step" => "build" }, "roles" => ROLES }.to_yaml)
      work = File.join(tmp, "work")
      FileUtils.mkdir_p(work)
      at = AcceptanceRun.new(dir, work).call { |a| a.resume_after_stop = false }
      env = { "WF_STATE_DIR" => at.store.root, "XDG_STATE_HOME" => File.join(tmp, "state"), "PATH" => ENV.fetch("PATH") }
      Wf::Trust.from_env(env).trust!(Wf::Loader.digest(wf))
      path = at.events.find { |e| e["type"] == "worktree.created" }["payload"]["path"]
      before = at.events.size

      FileUtils.rm_rf(path)
      code, _out, err = resume(at, env, work, AcceptanceRun::RUN)
      assert_equal 1, code
      assert_match(/worktree #{Regexp.escape(path)} is gone/, err)
      assert_equal before, at.events.size
    end
  end

  # A run that bound an owner key is resumed only with that key.
  def test_a_different_owner_key_is_refused
    wf = "human :owner\n#{WORKFLOW}"
    with_tmp do |tmp|
      dir = File.join(tmp, "at")
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "workflow.rb"), wf)
      File.write(File.join(dir, "script.yml"),
                 { "run" => { "workflow" => "fix", "request" => "do it" },
                   "stop_after" => { "type" => "step.reported", "step" => "build" }, "roles" => ROLES }.to_yaml)
      work = File.join(tmp, "work")
      FileUtils.mkdir_p(work)
      at = AcceptanceRun.new(dir, work).call { |a| a.resume_after_stop = false }
      env = { "WF_STATE_DIR" => at.store.root, "XDG_STATE_HOME" => File.join(tmp, "other-state"),
              "PATH" => ENV.fetch("PATH") }
      Wf::Trust.from_env(env).trust!(Wf::Loader.digest(wf))
      before = at.events.size

      code, _out, err = resume(at, env, work, AcceptanceRun::RUN)
      assert_equal 1, code
      assert_match(/no owner key/, err)

      other = Wf::OwnerKey.init!(Wf::OwnerKey.dir(env))
      code, _out, err = resume(at, env, work, AcceptanceRun::RUN)
      assert_equal 1, code
      assert_includes err, "#{other.key_id} is not the one this run bound (#{at.owner_key.key_id})"
      assert_equal before, at.events.size
    end
  end

  # Setup that a dead runner left half done is refused, never resumed into the
  # main checkout or with scripts unpinned.
  def setup_stopped(workflow, stop_after, files: {})
    with_tmp do |tmp|
      dir = File.join(tmp, "at")
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "workflow.rb"), workflow)
      files.each do |path, text|
        FileUtils.mkdir_p(File.dirname(File.join(dir, path)))
        File.write(File.join(dir, path), text)
      end
      File.write(File.join(dir, "script.yml"),
                 { "run" => { "workflow" => "fix", "request" => "do it" }, "stop_after" => stop_after,
                   "roles" => ROLES }.to_yaml)
      work = File.join(tmp, "work")
      FileUtils.mkdir_p(work)
      at = AcceptanceRun.new(dir, work).call { |a| a.resume_after_stop = false }
      env = { "WF_STATE_DIR" => at.store.root, "XDG_STATE_HOME" => File.join(work, "state"), "PATH" => ENV.fetch("PATH") }
      Wf::Trust.from_env(env).trust!(Wf::Loader.digest(workflow))
      before = at.events.size
      code, _out, err = resume(at, env, work, AcceptanceRun::RUN)
      assert_equal 1, code
      assert_equal before, at.events.size
      err
    end
  end

  def test_a_worktree_workflow_stopped_before_its_worktree_is_refused
    err = setup_stopped("worktree\n#{WORKFLOW}", { "type" => "run.started" })
    assert_match(/died before its worktree was created; start a fresh wf run/, err)
  end

  def test_a_human_workflow_stopped_before_the_owner_is_bound_is_refused
    err = setup_stopped("human :owner\n#{WORKFLOW}", { "type" => "run.started" })
    assert_match(/died before its owner was bound/, err)
  end

  def test_a_run_stopped_before_its_scripts_were_pinned_is_refused
    wf = "script :tests, run: \"bin/test\"\n#{WORKFLOW}"
    err = setup_stopped(wf, { "type" => "run.started" }, files: { "bin/test" => "#!/bin/sh\nexit 0\n" })
    assert_match(/died while pinning scripts \(tests unpinned\)/, err)
  end

  # A stand-in daemon: holds the daemon's lock and answers each request with
  # answer, recording what it was sent.
  def fake_daemon(env, answer)
    paths = Wf::Daemon::Paths.new(env).prepare!
    requests = []
    File.open(paths.lock, File::RDWR | File::CREAT, 0o600) do |lock|
      lock.flock(File::LOCK_EX)
      server = UNIXServer.new(paths.socket)
      thread = Thread.new do
        loop do
          conn = server.accept
          requests << JSON.parse(conn.gets)
          conn.puts JSON.generate(answer)
          conn.close
        end
      end
      yield requests
    ensure
      thread&.kill
      server&.close
      FileUtils.rm_f(paths.socket)
    end
  end

  def test_background_sends_resume_with_the_runs_recorded_dir_and_root
    stale do |at, env, work|
      before = at.events.size
      fake_daemon(env, { "ok" => true, "run" => AcceptanceRun::RUN }) do |requests|
        code, out, err = resume(at, env.merge("HERDR_ENV" => "1", "WF_ROLE" => "dev"), File.dirname(work),
                                AcceptanceRun::RUN, "--background")
        assert_equal 0, code, err
        assert_equal "wf: #{AcceptanceRun::RUN} resumed in the daemon\n", out
        assert_equal 1, requests.size
        r = requests.first
        assert_equal ["resume", at.store.root, work, AcceptanceRun::RUN],
                     r.values_at("op", "root", "dir", "run")
        assert_equal({ "HERDR_ENV" => "1", "PATH" => env["PATH"], "WF_STATE_DIR" => env["WF_STATE_DIR"],
                       "XDG_STATE_HOME" => env["XDG_STATE_HOME"] }, r["env"])
        refute r["recover"]
      end
      assert_equal before, at.events.size
    end
  end

  def test_background_refuses_a_live_run_before_any_request
    stale do |at, env, work|
      fake_daemon(env, { "ok" => true }) do |requests|
        code, _out, err = at.store.hold_run(AcceptanceRun::RUN) do
          resume(at, env, work, "--background", AcceptanceRun::RUN)
        end
        assert_equal 1, code
        assert_match(/run r-0001 is live/, err)
        assert_empty requests
      end
    end
  end

  def test_background_says_the_daemons_refusal
    stale do |at, env, work|
      fake_daemon(env, { "ok" => false, "error" => "wf: no" }) do
        assert_equal [1, "", "wf: no\n"], resume(at, env, work, AcceptanceRun::RUN, "--background")
      end
    end
  end

  def test_background_without_a_daemon_is_refused
    stale do |at, env, work|
      code, _out, err = resume(at, env, work, AcceptanceRun::RUN, "--background")
      assert_equal 1, code
      assert_match(/the daemon is not running/, err)
    end
  end
  # Cycle daemon 08: `wf resume <run> --recover`, the daemon's recovery.
  def not_resumed(at) = at.events.select { |e| e["type"] == "run.not_resumed" }

  def test_recover_resumes_and_records_run_recovered
    stale do |at, env, work|
      code, _out, err = resume(at, env, work, AcceptanceRun::RUN, "--recover")
      assert_equal 0, code, err
      rec = at.events.find { |e| e["type"] == "run.recovered" } or flunk("no run.recovered")
      assert_equal %w[daemon build agent], rec["payload"].values_at("by", "step", "kind")
      assert_equal "done", Wf::Signatures.project(at.events).state.to_s
    end
  end

  def test_recover_records_a_refusal_as_run_not_resumed_and_leaves_the_run_stale
    stale do |at, env, work, digest|
      File.delete(File.join(Wf::Trust.from_env(env).dir, digest))
      code, _out, err = resume(at, env, work, AcceptanceRun::RUN, "--recover")
      assert_equal 1, code
      assert_includes err, "wf trust #{digest}"
      nr = not_resumed(at)
      assert_equal 1, nr.size
      assert_equal "runner", nr.first["author"]
      assert_equal({ "by" => "daemon", "cause" => "recover", "reason" => err.lines.first.chomp.delete_prefix("wf: ") },
                   nr.first["payload"])
      state = Wf::Signatures.project(at.events)
      assert state.running?
      refute at.store.live?(AcceptanceRun::RUN)
      assert_equal "recover", state.not_resumed[:cause]
    end
  end

  # A stop request refuses the resume, and that is the stop's doing, not
  # the run's: nothing is recorded, as Recovery#refused records nothing then.
  def test_recover_records_nothing_while_a_stop_is_requested
    stale do |at, env, work|
      Wf::Daemon::StopFlag.new(env).write!(why: "kernel update")
      code, _out, err = resume(at, env, work, AcceptanceRun::RUN, "--recover")
      assert_equal 1, code
      assert_match(/wf is stopping/, err)
      assert_empty not_resumed(at)
    end
  end

  def test_recover_records_nothing_for_a_live_or_ended_run
    stale do |at, env, work|
      code, = at.store.hold_run(AcceptanceRun::RUN) { resume(at, env, work, AcceptanceRun::RUN, "--recover") }
      assert_equal 1, code
      at.store.append(AcceptanceRun::RUN, type: "run.ended", author: "runner",
                                          payload: { "cause" => "blocked", "reason" => "no_result", "rc" => 1 })
      code, = resume(at, env, work, AcceptanceRun::RUN, "--recover")
      assert_equal 1, code
      assert_empty not_resumed(at)
      code, = resume(at, env, work, "r-nope", "--recover")
      assert_equal 1, code
      refute Dir.exist?(File.join(at.store.root, "runs", "r-nope"))
    end
  end

  def test_recover_records_an_adapter_error_at_bind
    stale do |at, env, work|
      adapter = Wf::Adapters::Fake.new({ "unreachable" => true }, clock: at.clock, post: ->(*) { 0 })
      def adapter.bind! = raise(Wf::Adapter::Error, "herdr: herdr not found on PATH")
      err = StringIO.new
      code = Wf::CLI.start(["resume", AcceptanceRun::RUN, "--recover"], env: env, cwd: work, out: StringIO.new, err: err,
                                                                         clock: at.clock, adapter: adapter)
      assert_equal 1, code
      assert_equal "herdr: herdr not found on PATH\n", err.string
      assert_equal ["herdr: herdr not found on PATH"], not_resumed(at).map { |e| e["payload"]["reason"] }
      refute at.store.live?(AcceptanceRun::RUN)
    end
  end
end

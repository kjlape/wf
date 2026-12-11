# frozen_string_literal: true

require "test_helper"
require "open3"
require "pty"

# Cycle detach 07: wf run in a terminal says how to move the run to the
# daemon; the same command as a daemon child (WF_DAEMON_CHILD) does not.
class DetachHintTest < Minitest::Test
  include WfTestHelpers

  GIT_ENV = { "GIT_AUTHOR_NAME" => "t", "GIT_AUTHOR_EMAIL" => "t@example.invalid",
              "GIT_COMMITTER_NAME" => "t", "GIT_COMMITTER_EMAIL" => "t@example.invalid" }.freeze
  WORKFLOW = <<~RUBY
    script :prep, run: "true"

    workflow :fix do
      step :prep, by: :prep
    end
  RUBY

  # before: given the env, what is done before wf run.
  # stdin: what wf run reads its terminal from; no tty unless a test says so.
  def wf_run(extra_env = {}, stdin: StringIO.new, before: ->(_env) {})
    with_tmp do |tmp|
      env = { "XDG_STATE_HOME" => File.join(tmp, "s"), "XDG_CONFIG_HOME" => File.join(tmp, "c"), "HOME" => tmp,
              "PATH" => ENV.fetch("PATH"), **GIT_ENV }
      repo = File.join(tmp, "notes")
      FileUtils.mkdir_p(repo)
      File.write(File.join(repo, "workflow.rb"), WORKFLOW)
      [%w[init --quiet --initial-branch=main], %w[add -A], %w[commit --quiet -m init]].each do |args|
        _, e, st = Open3.capture3(GIT_ENV, "git", "-C", repo, *args)
        raise e unless st.success?
      end
      Wf::Trust.from_env(env).trust!(Wf::Loader.digest(WORKFLOW))
      before.call(env)
      err = StringIO.new
      clock = Wf::FakeClock.new
      code = Wf::CLI.start(%w[run fix x], env: env.merge(extra_env), cwd: repo, stdin: stdin, out: StringIO.new,
                                          err: err, clock: clock, adapter: Wf::Adapters::Fake.new({}, clock: clock, post: ->(*) { 0 }))
      yield code, err.string, err.string[/\br-\h+/]
    end
  end

  def test_wf_run_in_a_terminal_starts_with_the_detach_hint
    master, slave = PTY.open
    wf_run(stdin: slave) do |code, err, run|
      assert_equal 0, code, err
      assert_equal "wf: #{run} started (fix); wf detach #{run} or Ctrl-\\ moves it to the daemon\n", err.lines.first
    end
  ensure
    master&.close
    slave&.close
  end

  # Ctrl-\ is trapped only when stdin is a tty: pressed untrapped, it would
  # kill the runner, so the hint leaves it out.
  def test_with_stdin_no_tty_the_hint_leaves_the_key_out
    wf_run(stdin: StringIO.new) do |code, err, run|
      assert_equal 0, code, err
      assert_equal "wf: #{run} started (fix); wf detach #{run} moves it to the daemon\n", err.lines.first
    end
  end

  def test_wf_run_as_a_daemon_child_keeps_the_plain_line
    wf_run({ Wf::Daemon::CHILD_MARK => "1" }) do |code, err, run|
      assert_equal 0, code, err
      assert_equal "wf: run #{run} started: workflow fix\n", err.lines.first
      refute_includes err, "wf detach"
    end
  end

  # A daemon from before WF_DAEMON_CHILD gives its children no mark, but is
  # their parent.
  def test_wf_run_as_a_child_of_an_older_wfs_daemon_keeps_the_plain_line
    with_lock(Process.ppid, held: true) do |before|
      wf_run({ "WF_STATE_DIR" => ".wf" }, before: before) do |_, err, run|
        assert_equal "wf: run #{run} started: workflow fix\n", err.lines.first
      end
    end
  end

  def test_a_pid_a_dead_daemon_left_does_not_make_wf_run_its_child
    with_lock(Process.ppid, held: false) do |before|
      wf_run({ "WF_STATE_DIR" => ".wf" }, before: before) { |_, err| assert_includes err.lines.first, "wf detach" }
    end
  end

  def test_a_daemon_that_is_not_its_parent_does_not_make_wf_run_its_child
    with_lock(Process.pid, held: true) do |before|
      wf_run({ "WF_STATE_DIR" => ".wf" }, before: before) { |_, err| assert_includes err.lines.first, "wf detach" }
    end
  end

  # Yields what writes the daemon's lock file, naming pid, locked or not.
  def with_lock(pid, held:)
    lock = nil
    yield(lambda do |env|
      path = Wf::Daemon::Paths.new(env).lock
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, "#{pid}\n")
      (lock = File.open(path)).flock(File::LOCK_EX) if held
    end)
  ensure
    lock&.close
  end
end

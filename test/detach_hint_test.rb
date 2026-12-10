# frozen_string_literal: true

require "test_helper"
require "open3"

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

  def wf_run(extra_env = {})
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
      err = StringIO.new
      clock = Wf::FakeClock.new
      code = Wf::CLI.start(%w[run fix x], env: env.merge(extra_env), cwd: repo, out: StringIO.new, err: err, clock: clock,
                                          adapter: Wf::Adapters::Fake.new({}, clock: clock, post: ->(*) { 0 }))
      yield code, err.string, err.string[/\br-\h+/]
    end
  end

  def test_wf_run_in_a_terminal_starts_with_the_detach_hint
    wf_run do |code, err, run|
      assert_equal 0, code, err
      assert_equal "wf: #{run} started (fix); wf detach #{run} or Ctrl-\\ moves it to the daemon\n", err.lines.first
    end
  end

  def test_wf_run_as_a_daemon_child_keeps_the_plain_line
    wf_run(Wf::Daemon::CHILD_MARK => "1") do |code, err, run|
      assert_equal 0, code, err
      assert_equal "wf: run #{run} started: workflow fix\n", err.lines.first
      refute_includes err, "wf detach"
    end
  end
end

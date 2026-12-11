# frozen_string_literal: true

require "test_helper"
require "rbconfig"

# The commands wf runs for itself while a runner traps Ctrl-\ (test/detach_key_test.rb
# presses it): they ignore SIGQUIT, and are otherwise as Open3.capture3's.
class SubprocessTest < Minitest::Test
  ONCE = <<~RUBY # killed the first time, before it reads anything
    Process.setrlimit(:CORE, 0)
    trap("QUIT", "SYSTEM_DEFAULT")
    Process.kill("QUIT", $$) && sleep unless File.exist?(ARGV[0]) || !File.write(ARGV[0], "")
    print "ran", $stdin.read
  RUBY

  def setup = Wf::Subprocess.quit_trapped = true
  def teardown = Wf::Subprocess.quit_trapped = false

  def ruby(code, *args) = Wf::Subprocess.capture3(RbConfig.ruby, "-e", code, *args)

  def test_it_ignores_sigquit_only_while_the_key_is_trapped
    ignored = 'print trap("QUIT", "SYSTEM_DEFAULT")'
    assert_equal "IGNORE", ruby(ignored).first
    Wf::Subprocess.quit_trapped = false
    refute_equal "IGNORE", ruby(ignored).first
  end

  def test_the_output_status_and_arguments_are_the_commands
    out, err, st = ruby('print ARGV.inspect; warn "no"; exit 3', "a b", "$HOME", "")
    assert_equal ['["a b", "$HOME", ""]', "no\n", 3], [out, err, st.exitstatus]
  end

  # As the tmux adapter calls it: an env whose nils unset, and stdin.
  def test_it_takes_an_env_and_stdin_as_open3_does
    ENV["WF_TEST_UNSET"] = "outer"
    [true, false].each do |trapped|
      Wf::Subprocess.quit_trapped = trapped
      out, = Wf::Subprocess.capture3({ "WF_TEST_SET" => "a b", "WF_TEST_UNSET" => nil }, RbConfig.ruby, "-e",
                                     'print ENV["WF_TEST_SET"], ENV["WF_TEST_UNSET"].inspect, $stdin.read', stdin_data: "in")
      assert_equal "a bnilin", out
    end
  ensure
    ENV.delete("WF_TEST_UNSET")
  end

  def test_a_command_run_again_is_given_its_stdin_again
    Dir.mktmpdir do |dir|
      out, = Wf::Subprocess.capture3({}, RbConfig.ruby, "-e", ONCE, File.join(dir, "killed"), stdin_data: "in")
      assert_equal "ranin", out
    end
  end

  # Every command a runner runs goes this way: tmux, its ps, and the git
  # that resolves the project.
  def test_tmux_ps_and_the_projects_git_ignore_sigquit
    Dir.mktmpdir do |dir|
      %w[tmux ps git].each do |name|
        File.write(File.join(dir, name), <<~RUBY)
          #!#{RbConfig.ruby}
          File.write("#{dir}/calls", "#{name} \#{trap("QUIT", "SYSTEM_DEFAULT")}\\n", mode: "a")
          print "#{dir}" if ARGV.include?("--show-toplevel")
        RUBY
        File.chmod(0o755, File.join(dir, name))
      end
      path = ENV.fetch("PATH")
      ENV["PATH"] = dir
      Wf::Adapters::Tmux::Shell.new("tmux").call("-V")
      Wf::Adapters::Tmux::TPGID.call(1)
      Wf::Project.new(cwd: dir, env: { "HOME" => dir })
      assert_equal ["tmux IGNORE", "ps IGNORE", "git IGNORE"], File.readlines(File.join(dir, "calls"), chomp: true).uniq
    ensure
      ENV["PATH"] = path
    end
  end

  def test_a_command_that_is_not_there_raises_as_spawning_it_does
    assert_raises(Errno::ENOENT) { Wf::Subprocess.capture3(NO_HERDR) }
    assert_raises(Errno::EACCES) { Wf::Subprocess.capture3(__FILE__) }
  end

  # As git does when a hook of the repository's calls a command that is not there.
  def test_a_command_that_exits_127_or_126_itself_is_not_taken_for_one_that_is_missing
    [127, 126].each do |rc|
      _, err, st = ruby("warn 'hook: foo: not found'; exit #{rc}")
      assert_equal ["hook: foo: not found\n", rc], [err, st.exitstatus]
    end
  end

  # The PATH searched is the one the command is given.
  def test_a_command_is_looked_for_on_the_path_it_is_given
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "wf-test-cmd"), "#!/bin/sh\nexit ${1:-127}\n")
      run = ->(path) { Wf::Subprocess.capture3({ "PATH" => path }, "wf-test-cmd").last.exitstatus }
      assert_raises(Errno::EACCES) { run.(dir) }
      File.chmod(0o755, File.join(dir, "wf-test-cmd"))
      assert_equal 127, run.("/nonexistent:#{dir}")
      assert_raises(Errno::ENOENT) { run.("/nonexistent") }
    end
  end

  # The key in the moment before the shell ignores it.
  def test_a_command_killed_by_sigquit_before_it_started_is_run_again
    Dir.mktmpdir do |dir|
      assert_equal "ran", ruby(ONCE, File.join(dir, "killed")).first
    end
  end
end

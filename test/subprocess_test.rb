# frozen_string_literal: true

require "test_helper"
require "rbconfig"

# The commands wf runs for itself while a runner traps Ctrl-\ (test/detach_key_test.rb
# presses it): they ignore SIGQUIT, and are otherwise as Open3.capture3's.
class SubprocessTest < Minitest::Test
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

  def test_a_command_that_is_not_there_raises_as_spawning_it_does
    assert_raises(Errno::ENOENT) { Wf::Subprocess.capture3(NO_HERDR) }
    assert_raises(Errno::EACCES) { Wf::Subprocess.capture3(__FILE__) }
  end

  # The key in the moment before the shell ignores it.
  def test_a_command_killed_by_sigquit_before_it_started_is_run_again
    Dir.mktmpdir do |dir|
      once = <<~RUBY
        Process.setrlimit(:CORE, 0)
        trap("QUIT", "SYSTEM_DEFAULT")
        Process.kill("QUIT", $$) && sleep unless File.exist?(ARGV[0]) || !File.write(ARGV[0], "")
        print "ran"
      RUBY
      assert_equal "ran", ruby(once, File.join(dir, "killed")).first
    end
  end
end

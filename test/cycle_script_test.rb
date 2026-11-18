# frozen_string_literal: true

require "test_helper"
require "open3"

# script/cycle, the repo's DX helper for running a cycle's iterations. Every
# run here is a dry run against fixture cycles under a temp CYCLE_ROOT.
class CycleScriptTest < Minitest::Test
  include WfTestHelpers

  SCRIPT = File.expand_path("../script/cycle", __dir__)

  def fixture
    with_tmp do |root|
      @root = root
      write("cycles/alpha/00-overview.md", "# alpha\n\nStatus: in progress.\n")
      write("cycles/alpha/01-first.md", "# 01\n\nStatus: done (r-1).\n")
      write("cycles/alpha/02-second.md", "# 02\n\nStatus: not started.\n")
      write("cycles/alpha/03-third.md", "# 03\n\nStatus: not started.\n")
      write("cycles/beta/00-overview.md", "# beta\n")
      write("cycles/notes/README.md", "not a cycle: no overview\n")
      yield
    end
  end

  def write(path, text)
    FileUtils.mkdir_p(File.dirname(File.join(@root, path)))
    File.write(File.join(@root, path), text)
  end

  def cycle(*args)
    out, err, st = Open3.capture3({ "CYCLE_ROOT" => @root }, SCRIPT, *args)
    [st.exitstatus, out, err]
  end

  def test_use_persists_the_cycle_and_show_marks_the_next_iteration
    fixture do
      rc, out, = cycle
      assert_equal 0, rc
      assert_includes out, "no current cycle"
      assert_equal [0, "current cycle: alpha\n", ""], cycle("use", "cycles/alpha/")
      assert_equal "alpha\n", File.read(File.join(@root, "tmp", "cycle"))
      _, out, = cycle
      assert_match(/^  01  01-first\s+done \(r-1\)$/, out)
      assert_match(/^> 02  02-second\s+not started$/, out)
      assert_match(/^\* alpha$/, cycle("list")[1])
      refute_includes cycle("list")[1], "notes"
    end
  end

  def test_run_builds_the_convention_request
    fixture do
      cycle("use", "alpha")
      request = '"Build cycles/alpha/03-third.md. Read cycles/alpha/00-overview.md first."'
      assert_equal [0, "exe/wf run fix #{request}\n", ""], cycle("run", "3", "-n")
      assert_equal [0, "exe/wf run gated #{request}\n", ""], cycle("run", "03", "--gated", "-n")
      assert_equal [0, "exe/wf run demo #{request}\n", ""], cycle("run", "3", "-w", "demo", "-n")
      assert_includes cycle("run", "next", "-n")[1], "02-second.md"
    end
  end

  def test_run_refuses_a_done_iteration_unless_forced
    fixture do
      cycle("use", "alpha")
      rc, _, err = cycle("run", "1", "-n")
      assert_equal 1, rc
      assert_includes err, "already done (r-1); pass --force"
      assert_includes cycle("run", "1", "-n", "--force")[1], "01-first.md"
    end
  end

  def test_errors_name_what_is_wrong
    fixture do
      assert_includes cycle("run", "1", "-n")[2], "no current cycle"
      assert_includes cycle("use", "gamma")[2], 'no cycle "gamma" (cycles: alpha, beta)'
      cycle("use", "alpha")
      assert_includes cycle("run", "9", "-n")[2], "has no iteration 9 (has: 1, 2, 3)"
      assert_includes cycle("run", "x", "-n")[2], "must be a number or 'next'"
      cycle("use", "beta")
      assert_includes cycle("run", "next", "-n")[2], "cycle beta has no iterations"
    end
  end
end

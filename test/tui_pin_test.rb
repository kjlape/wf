# frozen_string_literal: true

require "test_helper"
require "wf/tui"

# A workflow.rb pinned to an older wf, with migration steps since, says so on
# the TUI's top line, as `wf run` and `wf where` do.
class TuiPinTest < Minitest::Test
  include WfTestHelpers

  NOW = Time.utc(2026, 12, 4, 12, 0, 0)
  NOTE = "workflow.rb pinned to wf 0.2.0; wf migrate"

  def app(behind: "0.2.0", untrusted: nil)
    Wf::Tui::App.new(owner_key_id: "k", state_dir: "/s")
                .update(Wf::Tui::App::Poll.new(entries: [], now: NOW, behind: behind, untrusted: untrusted))
  end

  def header(a, width: 120) = Wf::Tui::Frame.build(a, width: width, height: 6).first.rstrip

  def test_the_top_line_says_the_pin_is_behind
    assert_equal "wf  owner k  /s  #{NOTE}", header(app)
    assert_equal "wf  owner k  /s", header(app(behind: nil))
  end

  def test_after_untrusted_and_the_start_is_cut_to_fit
    line = header(app(untrusted: "a" * 64), width: 80)
    assert line.end_with?("  #{Wf::Tui::Frame::UNTRUSTED}  #{NOTE}"), line
    assert_equal 80, line.length
  end

  def test_a_poll_sets_and_clears_it
    a = app(behind: nil)
    assert_nil a.behind
    a = a.update(Wf::Tui::App::Poll.new(entries: [], now: NOW, behind: "0.2.0"))
    assert_equal "0.2.0", a.behind
    assert_nil a.update(Wf::Tui::App::Poll.new(entries: [], now: NOW)).behind
  end

  def test_behind_reads_the_pin_without_running_the_workflow
    with_tmp do |dir|
      path = File.join(dir, "workflow.rb")
      File.write(path, %(raise "never run"\nwf_version "0.2.0"\n))
      assert_equal "0.2.0", Wf::Tui::WorkflowTrust.behind(path)
      File.write(path, %(wf_version "#{Wf::VERSION}"\n))
      assert_nil Wf::Tui::WorkflowTrust.behind(path)
      File.write(path, "workflow(:f) {}\n")
      assert_nil Wf::Tui::WorkflowTrust.behind(path)
      File.delete(path)
      assert_nil Wf::Tui::WorkflowTrust.behind(path)
    end
  end
end

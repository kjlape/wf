# frozen_string_literal: true

require "test_helper"

# Daemon 06: the stop request every runner reads at its step boundaries
# (overview D5). Every test points XDG_STATE_HOME at a temp dir.
class StopFlagTest < Minitest::Test
  include WfTestHelpers

  def flag(tmp, boot_id: "boot-a")
    Wf::Daemon::StopFlag.new({ "XDG_STATE_HOME" => File.join(tmp, "state") }, boot_id: boot_id,
                                                                              clock: Wf::FakeClock.new)
  end

  def test_no_file_is_no_request
    with_tmp { |tmp| assert_nil flag(tmp).request }
  end

  def test_the_file_lives_under_the_daemon_state_dir
    with_tmp do |tmp|
      assert_equal File.join(tmp, "state", "wf", "daemon", "stop.json"), flag(tmp).path
    end
  end

  def test_write_then_read_gives_the_request
    with_tmp do |tmp|
      written = flag(tmp).write!(why: "kernel update")
      assert_match(/\As-\h{4}\z/, written[:id])
      read = flag(tmp).request
      assert_equal written, read
      assert_equal "kernel update", read[:why]
      assert_equal "owner", read[:by]
      assert_equal "boot-a", read[:boot_id]
      assert_equal "2026-11-16T22:00:00Z", read[:at]
      assert_equal "700", format("%o", File.stat(File.dirname(flag(tmp).path)).mode & 0o777)
    end
  end

  def test_write_keeps_a_given_id_and_a_null_why
    with_tmp do |tmp|
      flag(tmp).write!(why: nil, id: "s-beef")
      assert_equal "s-beef", flag(tmp).request[:id]
      assert_nil flag(tmp).request[:why]
    end
  end

  def test_clear_removes_it
    with_tmp do |tmp|
      flag(tmp).write!(why: "x")
      flag(tmp).clear!
      assert_nil flag(tmp).request
      flag(tmp).clear! # twice is fine
    end
  end

  def test_another_boots_request_is_ignored
    with_tmp do |tmp|
      flag(tmp, boot_id: "boot-a").write!(why: "reboot")
      assert_nil flag(tmp, boot_id: "boot-b").request
    end
  end

  def test_no_boot_id_matches_no_boot_id
    with_tmp do |tmp|
      flag(tmp, boot_id: "").write!(why: "x")
      assert_equal "x", flag(tmp, boot_id: "").request[:why]
    end
  end

  def test_an_unreadable_or_malformed_file_is_no_request
    with_tmp do |tmp|
      f = flag(tmp)
      FileUtils.mkdir_p(File.dirname(f.path))
      File.write(f.path, "{not json")
      assert_nil f.request
      File.write(f.path, "[1, 2]")
      assert_nil f.request
      File.write(f.path, "")
      assert_nil f.request
    end
  end

  def test_boot_id_reads_the_kernels_or_is_empty
    id = Wf::Daemon::StopFlag.boot_id
    assert_kind_of String, id
    refute_includes id, "\n"
    assert_equal "", Wf::Daemon::StopFlag.boot_id(File.join(Dir.tmpdir, "no-such-boot-id"))
  end
end

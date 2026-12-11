# frozen_string_literal: true

require "test_helper"

class StoreTest < Minitest::Test
  include WfTestHelpers

  def store(dir) = Wf::Store.new(File.join(dir, ".wf"), clock: Wf::FakeClock.new)

  def test_append_assigns_seq_and_id
    with_tmp do |dir|
      s = store(dir)
      a = s.append("r-1", type: "x", author: "runner", payload: { "n" => 1 })
      b = s.append("r-1", type: "y", author: "runner", payload: {})
      assert_equal [1, "r-1:1"], [a["seq"], a["id"]]
      assert_equal [2, "r-1:2"], [b["seq"], b["id"]]
      assert_equal %w[x y], s.events("r-1").map { |e| e["type"] }
      assert_equal "2026-11-16T22:00:00Z", a["ts"]
    end
  end

  def test_concurrent_appends_from_several_processes_lose_nothing
    with_tmp do |dir|
      root = File.join(dir, ".wf")
      pids = 6.times.map do |w|
        fork do
          s = Wf::Store.new(root, clock: Wf::Clock.new)
          40.times { |i| s.append("r-1", type: "t", author: "runner", payload: { "w" => w, "i" => i, "pad" => "x" * 500 }) }
          exit! 0
        end
      end
      pids.each { |p| Process.wait(p) }
      events = Wf::Store.new(root, clock: Wf::Clock.new).events("r-1")
      assert_equal 240, events.size
      assert_equal (1..240).to_a, events.map { |e| e["seq"] }
      6.times do |w|
        assert_equal (0...40).to_a, events.select { |e| e["payload"]["w"] == w }.map { |e| e["payload"]["i"] }
      end
    end
  end

  def test_readers_ignore_a_partial_final_line_and_appends_drop_it
    with_tmp do |dir|
      s = store(dir)
      s.append("r-1", type: "a", author: "runner", payload: {})
      File.open(s.events_path("r-1"), "a") { |f| f.write('{"seq":2,"type":"torn') }
      assert_equal %w[a], s.events("r-1").map { |e| e["type"] }
      e = s.append("r-1", type: "b", author: "runner", payload: {})
      assert_equal 2, e["seq"]
      assert_equal %w[a b], s.events("r-1").map { |x| x["type"] }
    end
  end

  def test_blobs_are_content_addressed_and_deduped
    with_tmp do |dir|
      s = store(dir)
      a = s.put_blob("hello")
      assert_equal Digest::SHA256.hexdigest("hello"), a
      mtime = File.mtime(s.blob_path(a))
      assert_equal a, s.put_blob("hello")
      assert_equal mtime, File.mtime(s.blob_path(a))
      assert_equal "hello", s.blob(a)
      assert_equal 1, Dir.children(File.join(dir, ".wf", "blobs")).size
    end
  end

  def test_blob_cap
    with_tmp do |dir|
      assert_raises(Wf::Store::Error) { store(dir).put_blob("x" * (Wf::Store::BLOB_CAP + 1)) }
    end
  end

  def test_large_inline_payload_fields_are_refused
    with_tmp do |dir|
      err = assert_raises(Wf::Store::Error) do
        store(dir).append("r-1", type: "t", author: "runner", payload: { "text" => "x" * 5000 })
      end
      assert_match(/text_ref/, err.message)
    end
  end

  # Ids from a stub that can create a run's directory just before handing
  # out its id: the race between the existence check and the mkdir.
  class RacingIds
    def initialize(ids, &before)
      @ids = ids.dup
      @before = before
    end

    def next
      id = @ids.shift || raise("RacingIds exhausted")
      @before&.call(id)
      id
    end
  end

  def test_a_claimed_run_is_live_while_the_block_runs
    with_tmp do |dir|
      s = store(dir)
      refute s.live?("r-1")
      s.claim_run(Wf::SequenceIds.new(["r-1"])) do |id|
        assert_equal "r-1", id
        assert s.live?("r-1")
        assert store(dir).live?("r-1"), "a second Store on the same root sees it too"
        assert_equal "#{Process.pid} r-1\n", File.read(s.run_lock_path("r-1"))
        assert_equal ["r-1"], s.live_runs
      end
      refute s.live?("r-1")
      refute store(dir).live?("r-1")
      assert_equal [], s.live_runs
      assert File.exist?(s.run_lock_path("r-1")), "the lock file is left behind"
      assert_equal "*\n", File.read(File.join(s.root, ".gitignore"))
    end
  end

  # A run refused before its first event (a stop request, a bind refusal)
  # leaves no runs/<id>/ behind; one that wrote an event keeps its log.
  def test_a_claim_whose_block_raises_before_any_event_leaves_no_run_directory
    with_tmp do |dir|
      s = store(dir)
      assert_raises(RuntimeError) { s.claim_run(Wf::SequenceIds.new(["r-1"])) { raise "refused" } }
      refute Dir.exist?(File.join(s.root, "runs", "r-1"))

      assert_raises(RuntimeError) do
        s.claim_run(Wf::SequenceIds.new(["r-2"])) do |id|
          s.append(id, type: "run.started", author: "runner", payload: {})
          raise "later"
        end
      end
      assert_equal ["r-2"], s.runs
    end
  end

  # A reader's live? check holds a shared lock for a moment; a resume taking
  # the run then waits it out, and is refused only by a holder.
  def test_hold_run_waits_out_a_live_check_but_not_a_holder
    with_tmp do |dir|
      s = store(dir)
      FileUtils.mkdir_p(File.dirname(s.run_lock_path("r-1")))
      probe = File.open(s.run_lock_path("r-1"), File::RDWR | File::CREAT)
      probe.flock(File::LOCK_SH)
      Thread.new { sleep 0.1; probe.close }
      held = false
      s.hold_run("r-1") { held = true }
      assert held
      s.hold_run("r-1") do
        assert_raises(Wf::Store::Locked) { store(dir).hold_run("r-1") { flunk } }
      end
    ensure
      probe&.close unless probe&.closed?
    end
  end

  def test_two_claims_on_one_root_both_hold_their_own_run
    with_tmp do |dir|
      a = store(dir)
      b = store(dir)
      a.claim_run(Wf::SequenceIds.new(["r-1"])) do |one|
        b.claim_run(Wf::SequenceIds.new(%w[r-1 r-2])) do |two|
          assert_equal %w[r-1 r-2], [one, two]
          assert_equal %w[r-1 r-2], a.live_runs
          assert_equal %w[r-1 r-2], b.live_runs
        end
        assert_equal ["r-1"], a.live_runs
      end
    end
  end

  def test_a_claim_skips_a_taken_id
    with_tmp do |dir|
      s = store(dir)
      FileUtils.mkdir_p(File.join(s.root, "runs", "r-1"))
      got = s.claim_run(Wf::SequenceIds.new(%w[r-1 r-1 r-2])) { |id| id }
      assert_equal "r-2", got
    end
  end

  def test_a_directory_created_just_before_the_mkdir_is_taken
    with_tmp do |dir|
      s = store(dir)
      ids = RacingIds.new(%w[r-1 r-2]) { |id| FileUtils.mkdir_p(File.join(s.root, "runs", id)) if id == "r-1" }
      assert_equal "r-2", s.claim_run(ids) { |id| id }
    end
  end

  def test_ten_taken_ids_raise
    with_tmp do |dir|
      s = store(dir)
      FileUtils.mkdir_p(File.join(s.root, "runs", "r-1"))
      err = assert_raises(Wf::Store::Error) { s.claim_run(Wf::SequenceIds.new(["r-1"] * 10)) { flunk } }
      assert_match(/could not generate an unused run id/, err.message)
    end
  end

  # Cycle detach 02 (Q1): a runner that traps the detach signal says so in
  # its lock, `<pid> <run> detach`; wf detach signals no other.
  def test_a_lock_held_for_a_runner_that_can_be_detached_says_so
    with_tmp do |dir|
      s = store(dir)
      s.claim_run(Wf::SequenceIds.new(["r-1"]), detach: true) do
        assert_equal "#{Process.pid} r-1 detach\n", File.read(s.run_lock_path("r-1"))
      end
      s.hold_run("r-1", detach: true) do
        assert_equal "#{Process.pid} r-1 detach\n", File.read(s.run_lock_path("r-1"))
      end
      s.hold_run("r-1") { assert_equal "#{Process.pid} r-1\n", File.read(s.run_lock_path("r-1")) }
    end
  end

  def test_holding_an_existing_runs_lock
    with_tmp do |dir|
      s = store(dir)
      s.append("r-1", type: "x", author: "runner", payload: {})
      s.hold_run("r-1") do
        assert s.live?("r-1")
        err = assert_raises(Wf::Store::Locked) { store(dir).hold_run("r-1") { flunk } }
        assert_match(/r-1/, err.message)
      end
      refute s.live?("r-1")
    end
  end

  # A runner from before per-run locks holds <state>/lock and names its run.
  def hold_old_lock(s, contents)
    FileUtils.mkdir_p(s.root)
    File.open(File.join(s.root, "lock"), File::RDWR | File::CREAT, 0o644) do |f|
      f.flock(File::LOCK_EX)
      f.write(contents)
      f.flush
      yield
    end
  end

  def test_an_old_runner_holding_the_directory_lock
    with_tmp do |dir|
      s = store(dir)
      hold_old_lock(s, "123 r-old\n") do
        assert s.live?("r-old")
        refute s.live?("r-new")
        assert_equal ["r-old"], s.live_runs
        assert_nil s.not_live_reason("r-old")
        err = assert_raises(Wf::Store::Locked) { s.claim_run(Wf::SequenceIds.new(["r-new"])) { flunk } }
        assert_equal "wf: a run is already live in this directory", err.message
        refute Dir.exist?(File.join(s.root, "runs", "r-new"))
      end
    end
  end

  def test_an_old_lock_no_one_holds_is_ignored_and_left
    with_tmp do |dir|
      s = store(dir)
      FileUtils.mkdir_p(s.root)
      File.write(File.join(s.root, "lock"), "123 r-old\n")
      refute s.live?("r-old")
      assert_equal "r-1", s.claim_run(Wf::SequenceIds.new(["r-1"])) { |id| id }
      assert_equal "123 r-old\n", File.read(File.join(s.root, "lock"))
    end
  end

  def test_not_live_reason_is_per_run
    with_tmp do |dir|
      s = store(dir)
      s.append("r-1", type: "x", author: "runner", payload: {})
      assert_equal "run r-1 is not live (no runner holds its lock)", s.not_live_reason("r-1")
      s.claim_run(Wf::SequenceIds.new(["r-2"])) do
        assert_equal "run r-1 is not live (no runner holds its lock)", s.not_live_reason("r-1")
        assert_nil s.not_live_reason("r-2")
      end
    end
  end
end

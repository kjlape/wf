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

  def test_run_lock_refuses_a_second_live_run
    with_tmp do |dir|
      s = store(dir)
      refute s.live?
      s.with_run_lock do
        assert s.live?
        err = assert_raises(Wf::Store::Locked) { store(dir).with_run_lock { flunk } }
        assert_equal "wf: a run is already live in this directory", err.message
      end
      refute s.live?
    end
  end

  def test_the_lock_names_its_run_once_claimed
    with_tmp do |dir|
      s = store(dir)
      assert_nil s.live_run
      s.with_run_lock do
        assert_nil s.live_run, "held but not yet claimed"
        s.claim("r-1")
        assert_equal "r-1", s.live_run
        assert_equal "r-1", store(dir).live_run, "a second Store on the same root reads it too"
        assert_equal "#{Process.pid} r-1\n", File.read(s.lock_path)
      end
      assert_nil s.live_run
      assert_nil store(dir).live_run
    end
  end

  def test_a_lock_file_left_behind_names_no_live_run
    with_tmp do |dir|
      s = store(dir)
      s.with_run_lock { s.claim("r-1") }
      assert_nil s.live_run
    end
  end

  def test_claim_needs_the_lock
    with_tmp do |dir|
      s = store(dir)
      assert_raises(Wf::Store::Error) { s.claim("r-1") }
      s.with_run_lock { nil }
      assert_raises(Wf::Store::Error) { s.claim("r-1") }
    end
  end
end

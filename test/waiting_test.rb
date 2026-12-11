# frozen_string_literal: true

require "test_helper"

# Trust and step hooks 08: the runs refused because their workflow isn't
# trusted, kept in $XDG_STATE_HOME/wf/waiting until it is.
class WaitingTest < Minitest::Test
  include WfTestHelpers

  HELPED = { "workflow.rb" => %(require_relative "lib/é"\n), "lib/é.rb" => %(# "quoted" \\ and\r\nlone \r\n) }.freeze

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-test"))
    @env = { "XDG_STATE_HOME" => File.join(@tmp, "state"), "HOME" => @tmp }
    @clock = Wf::FakeClock.new(Time.utc(2026, 12, 11, 9, 0, 0))
    @code = Wf::Bundle.new("workflow.rb" => HELLO)
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def waiting = Wf::Waiting.new(@env, clock: @clock)
  def dir = File.join(@tmp, "state", "wf", "waiting")
  def file = File.join(dir, "requests.json")
  def days(n) = @clock.sleep(n * 24 * 60 * 60)

  def keep(request = "add a button", **over)
    waiting.keep(root: "/roots/alpha", project: "acme/storefront", dir: "/src/alpha", workflow: "fix", request: request,
                 inputs: {}, branch: "main", bundle: @code, **over)
  end

  def each_run(requests = waiting.requests) = requests.flat_map { |r| r["runs"] }
  def set(state, n = 0) = waiting.change { |requests| each_run(requests)[n]["state"] = state }

  def test_a_run_waits_under_its_projects_request_for_that_code
    assert_equal :asked, keep(inputs: { "pr" => "42" }, asked_by: { "role" => "dev", "run" => "r-77c0" })
    request = waiting.requests.fetch(0)
    assert_match(/\Atrust-\h{16}\z/, request["id"])
    assert_equal({ "id" => request["id"], "root" => "/roots/alpha", "project" => "acme/storefront", "digest" => @code.digest,
                   "opened_at" => "2026-12-11T09:00:00Z", "sent_at" => nil, "ended" => nil, "ended_at" => nil,
                   "runs" => [{ "id" => "w-1", "dir" => "/src/alpha", "workflow" => "fix", "request" => "add a button",
                                "inputs" => { "pr" => "42" }, "branch" => "main",
                                "asked_by" => { "role" => "dev", "run" => "r-77c0" },
                                "at" => "2026-12-11T09:00:00Z", "state" => "waiting" }] }, request)

    assert_equal :added, keep("another")
    assert_equal %w[w-1 w-2], each_run.map { |r| r["id"] }
    assert_equal 1, waiting.requests.size
  end

  def test_the_same_run_waits_once
    keep(inputs: { "a" => "1", "b" => "2" })
    assert_equal :waiting, keep(inputs: { "b" => "2", "a" => "1" }, branch: "other", asked_by: { "role" => "dev", "run" => "r-1" })
    set("starting")
    assert_equal :waiting, keep(inputs: { "a" => "1", "b" => "2" })
    assert_equal 1, each_run.size
  end

  def test_a_different_request_input_or_directory_is_another_run
    assert_equal :asked, keep
    assert_equal :added, keep("add a button ")
    assert_equal :added, keep(inputs: { "pr" => "42" })
    assert_equal :added, keep(dir: "/src/alpha/sub")
    assert_equal :added, keep(workflow: "gated")
    assert_equal 5, each_run.size
  end

  def test_two_projects_with_the_same_code_have_a_request_each
    assert_equal :asked, keep
    assert_equal :asked, keep(root: "/roots/beta", project: "example/app")
    # A state root set by hand (WF_STATE_DIR) may hold several projects' runs.
    assert_equal :asked, keep(project: "example/app")
    assert_equal [%w[/roots/alpha acme/storefront], %w[/roots/beta example/app], %w[/roots/alpha example/app]],
                 waiting.requests.map { |r| r.values_at("root", "project") }
    assert_equal 3, waiting.requests.map { |r| r["id"] }.uniq.size
    assert_equal [@code.digest], Dir.children(File.join(dir, "code"))
  end

  # A hook sends nothing again under a key it once closed, and an adapter takes
  # an item with the same key for the request's.
  def test_a_requests_id_is_never_one_there_was_before
    ids = Array.new(400) do |i|
      keep(root: "/roots/#{i}")
      waiting.change { |requests| requests.shift["id"] }
    end
    assert_equal 400, ids.uniq.size
  end

  def test_a_request_sent_again_starts_its_seven_days_over
    keep
    request = waiting.requests[0]
    %w[2026-12-11T09:01:00Z 2026-12-11T09:02:00Z].each { |at| waiting.sent(request, at) }
    assert_equal "2026-12-11T09:01:00Z", waiting.requests[0]["sent_at"]
    @clock.sleep(180)
    waiting.sending(request, again: true)
    assert_equal "2026-12-11T09:03:00Z", waiting.requests[0]["sent_at"]
    waiting.sent({ **request, "id" => "trust-0000" }, "2026-12-11T09:04:00Z")
    assert_equal "2026-12-11T09:03:00Z", waiting.requests[0]["sent_at"]
  end

  def test_a_request_says_when_a_run_was_last_refused_for_it
    keep
    assert_nil waiting.requests[0]["refused_at"]
    keep
    assert_equal "2026-12-11T09:00:00Z", waiting.requests[0]["refused_at"]
    @clock.sleep(60)
    keep("another")
    assert_equal "2026-12-11T09:01:00Z", waiting.requests[0]["refused_at"]
  end

  def test_a_request_is_ended_only_as_it_was_seen
    keep
    seen = waiting.requests[0]
    keep("another")
    assert_nil waiting.end!(seen, "gone", runs: "withdrawn")
    seen = waiting.requests[0]
    set("starting")
    assert_nil waiting.end!(seen, "gone", runs: "withdrawn")
    assert_nil waiting.requests[0]["ended"]
    set("waiting")
    assert_equal "gone", waiting.end!(seen, "gone", runs: "withdrawn")["ended"]
    assert_equal [%w[gone 2026-12-11T09:00:00Z], %w[withdrawn withdrawn]],
                 [waiting.requests[0].values_at("ended", "ended_at"), each_run.map { |r| r["state"] }]
    assert_nil waiting.end!(seen, "expired", runs: "expired")
    assert_equal :asked, keep
  end

  def test_the_bundle_comes_back_byte_for_byte_or_not_at_all
    [@code, Wf::Bundle.new("workflow.rb" => "\xFF\x00\r\n"), Wf::Bundle.new(HELPED)].each do |code|
      keep(bundle: code)
      back = waiting.bundle(code.digest)
      assert_equal [code.bytes, code.digest, code.files], [back.bytes, back.digest, back.files]
    end

    path = File.join(dir, "code", @code.digest)
    File.write(path, HELLO + "# more")
    assert_nil waiting.bundle(@code.digest)
    File.delete(path)
    assert_nil waiting.bundle(@code.digest)
    assert_nil waiting.bundle("../requests.json")

    # A file that no longer is what its name says is written again.
    File.write(path, "other")
    keep("again")
    assert_equal @code.bytes, waiting.bundle(@code.digest).bytes
  end

  def test_the_eleventh_run_is_not_kept
    9.times { |i| keep("run #{i}") }
    # Another version of the code is another request of the same project.
    assert_equal :asked, keep(dir: "/src/beta", bundle: Wf::Bundle.new("workflow.rb" => "#{HELLO}# v2"))
    assert_equal :full, keep("run 10")
    assert_equal :waiting, keep("run 3")
    assert_equal 10, each_run.size
    assert_equal :asked, keep("run 10", root: "/roots/beta", project: "example/app")

    set("withdrawn")
    assert_equal :added, keep("run 10")
  end

  def test_two_processes_adding_at_once_keep_both
    ready, go = IO.pipe
    pids = Array.new(6) do |i|
      fork do
        go.close
        ready.close
        keep("run #{i}")
        exit!(0)
      end
    end
    [ready, go].each(&:close)
    assert(pids.map { |pid| Process.wait2(pid).last.success? }.all?)
    assert_equal 1, waiting.requests.size
    assert_equal (0..5).map { |i| "run #{i}" }, each_run.map { |r| r["request"] }.sort
    assert_equal 6, each_run.map { |r| r["id"] }.uniq.size
  end

  def test_a_declined_run_is_remembered_until_its_code_changes
    keep
    waiting.change do |requests|
      requests[0].merge!("ended" => "declined", "ended_at" => "2026-12-11T10:00:00Z")
      requests[0]["runs"][0]["state"] = "declined"
    end
    assert_equal :declined, keep
    assert_equal :asked, keep("something else")
    assert_equal :declined, keep
    assert_equal :asked, keep(dir: "/src/beta", bundle: Wf::Bundle.new("workflow.rb" => "#{HELLO}# v2"))

    days 8
    assert_equal :asked, keep
  end

  # The same question, as the item shows it: a worktree made for the next try.
  def test_a_declined_run_is_declined_in_every_worktree_and_clone_of_its_project
    keep
    waiting.decline!(waiting.requests[0], { "hook" => "github" }) { true }
    assert_equal :declined, keep(dir: "/src/wt", branch: "another")
    assert_equal :declined, keep(root: "/roots/clone", dir: "/src/clone")
    assert_equal :asked, keep(root: "/roots/beta", project: "example/app")
    assert_equal :asked, keep(dir: "/src/wt", inputs: { "pr" => "42" })
  end

  # An agent may go on editing the workflow and running it.
  def test_an_ended_request_is_kept_seven_days_and_its_code_is_not
    keep
    waiting.change { |requests| requests[0].merge!("ended" => "declined", "ended_at" => @clock.now.iso8601) }
    assert_empty Dir.children(File.join(dir, "code"))
    other = Wf::Bundle.new("workflow.rb" => "#{HELLO}# v2")
    days 6
    keep(bundle: other)
    assert_equal 2, waiting.requests.size
    days 2
    keep("another", bundle: other)
    assert_equal [other.digest], waiting.requests.map { |r| r["digest"] }
    assert_equal [other.digest], Dir.children(File.join(dir, "code"))
  end

  # Whether or not a hook ever sent it, so one that never goes out doesn't
  # hold its project's ten places for good.
  def test_a_run_waits_seven_days_and_refused_again_is_asked_again
    keep
    days 5
    waiting.change { |requests| requests[0]["sent_at"] = @clock.now.iso8601 }
    days 6
    assert_equal :waiting, keep
    days 2
    assert_equal :asked, keep
    assert_equal [["expired", %w[expired]], [nil, %w[waiting]]], waiting.requests.map { |r| [r["ended"], each_run([r]).map { |x| x["state"] }] }

    waiting.change { |requests| requests[1]["opened_at"] = "someday" }
    waiting.change { |requests| assert_equal %w[expired expired], requests.map { |r| r["ended"] } }
  end

  def test_a_request_with_no_run_left_takes_none
    keep
    set("started")
    assert_equal :asked, keep("another")
    assert_equal 2, waiting.requests.size
    days 8
    waiting.change { nil }
    assert_equal %w[another], each_run.map { |r| r["request"] }
  end

  def test_a_request_too_long_is_not_kept
    assert_equal :too_long, keep("x" * 20_001)
    assert_equal :too_long, keep("x" * 10_000, inputs: { "a" => "y" * 10_000 })
    assert_equal :too_long, keep("x", workflow: "y" * 20_000)
    refute Dir.exist?(dir)
    assert_equal :asked, keep("é" * 19_997)
  end

  # Its run could never start: a run's code is kept with it, up to so much.
  def test_code_too_long_to_run_is_not_kept
    assert_equal :too_long, keep(bundle: Wf::Bundle.new("workflow.rb" => "#{HELLO}##{"x" * Wf::Store::BLOB_CAP}"))
    refute Dir.exist?(dir)
    room = Wf::Store::BLOB_CAP - "#{HELLO}#\n".bytesize
    assert_equal :asked, keep(bundle: Wf::Bundle.new("workflow.rb" => "#{HELLO}##{"x" * room}\n"))
  end

  # What the shell gives under LC_ALL=C is the same bytes, not marked UTF-8.
  def test_text_is_kept_as_utf_8_or_not_at_all
    keep("añadir un botón".dup.force_encoding("US-ASCII"), dir: "/src/né".b)
    assert_equal ["añadir un botón", "/src/né"], each_run.first.values_at("request", "dir")
    assert_equal :waiting, keep("añadir un botón", dir: "/src/né")
    assert_raises(Wf::Waiting::Error) { keep("\xFF") }
    assert_raises(Wf::Waiting::Error) { keep("x", inputs: { "a" => "\xFF".b }) }
    assert_equal 1, each_run.size
  end

  # Who asked is shown, never trusted, and not worth refusing a run for.
  def test_an_asker_with_a_name_out_of_all_measure_is_left_out
    keep(asked_by: { "role" => "x" * 300, "run" => "r-1" })
    keep("2", asked_by: { "role" => "\xFF", "run" => "r-1" })
    keep("3", asked_by: { "role" => "dev", "run" => nil })
    assert_equal [nil, nil, nil], each_run.map { |r| r["asked_by"] }
  end

  # Any run anybody types comes by here.
  def test_taking_a_run_off_the_list_that_is_not_on_it_does_nothing
    off = ->(request, digest = @code.digest) do
      waiting.withdraw(dir: "/src/alpha", workflow: "fix", request: request, inputs: {}, digest: digest)
    end
    off.("add a button")
    refute Dir.exist?(dir)
    keep
    before = File.read(file)
    off.("\xFF")
    off.("another")
    off.("add a button", "0" * 64)
    assert_equal before, File.read(file)
    off.("add a button")
    assert_equal [%w[withdrawn], "trusted"], [each_run.map { |r| r["state"] }, waiting.requests[0]["ended"]]
    assert_equal :asked, keep
  end

  # A run typed for the daemon: nobody else starts it meanwhile, and one that
  # wasn't started goes on waiting.
  def test_a_run_handed_to_the_daemon_is_taken_for_as_long_as_that_takes
    over = lambda do |&block|
      waiting.hand_over(dir: "/src/alpha", workflow: "fix", request: "add a button", inputs: {}, digest: @code.digest, &block)
    end
    state = -> { each_run.last["state"] }
    assert_equal :ran, over.call { :ran }
    refute Dir.exist?(dir), "with nothing waiting, nothing is written"

    keep
    over.call do
      assert_equal "starting", state.call
      assert_empty waiting.startable(@code.digest)
      assert_empty waiting.abandon { { state: "failed", why: "dead" } }
      false
    end
    assert_equal ["waiting", nil], [state.call, waiting.requests[0]["ended"]]
    assert_raises(Wf::Daemon::Client::NotRunning) { over.call { raise Wf::Daemon::Client::NotRunning, "x" } }
    assert_equal "waiting", state.call
    # It may have started.
    assert_raises(Wf::Daemon::Client::Down) { over.call { raise Wf::Daemon::Client::Down, "x" } }
    assert_equal "withdrawn", state.call
    keep
    assert_equal :started, over.call { :started }
    assert_equal ["withdrawn", "trusted"], [state.call, waiting.requests.last["ended"]]
  end

  def test_an_unreadable_file_reads_empty
    assert_empty waiting.requests
    refute Dir.exist?(dir), "reading writes nothing"
    keep
    good = waiting.requests.fetch(0)
    bad = [{}, [], "x", nil, good.merge("id" => "../x"), good.merge("digest" => "x"), good.merge("root" => nil),
           good.merge("runs" => {}), good.merge("runs" => [nil]), good.merge("sent_at" => 3), good.merge("ended" => []),
           good.merge("runs" => [good["runs"][0].merge("inputs" => { "a" => 1 })]),
           good.merge("runs" => [good["runs"][0].merge("id" => "w-1\nx")]),
           good.merge("runs" => [good["runs"][0].merge("asked_by" => "dev")]),
           good.merge("runs" => [good["runs"][0].merge("state" => nil)])]
    File.write(file, JSON.generate("requests" => [*bad, good]))
    assert_equal [good], waiting.requests
    ["", "{", "[]", "3", "{\"requests\":{}}", "\xFF", "[" * 200].each do |text|
      File.binwrite(file, text)
      assert_empty waiting.requests, text
    end
    File.binwrite(file, %({"requests": [{"id": "\\ud800"}]}))
    assert_empty waiting.requests
    assert_equal [file], waiting.damaged, "until it's set aside"
  end

  # What's damaged is set aside as it's changed, and said, never taken for nothing waiting.
  def test_a_damaged_file_is_set_aside_as_it_is
    keep
    whole = File.read(file)
    good = waiting.requests.fetch(0)
    assert_empty waiting.damaged
    File.write(file, "{")
    assert_equal :asked, keep("another")
    aside = File.join(dir, "requests.json.damaged-20261211T090000Z")
    assert_equal [[aside], "{"], [waiting.damaged, File.read(aside)]
    assert_equal ["another"], each_run.map { |r| r["request"] }

    # One with a request it can't read keeps those it can, and a copy.
    File.write(file, JSON.generate("requests" => [good, { "id" => "x" }]))
    @clock.sleep(1)
    set("waiting")
    again = File.join(dir, "requests.json.damaged-20261211T090001Z")
    assert_equal [aside, again], waiting.damaged
    assert_equal [good["id"]], waiting.requests.map { |r| r["id"] }
    assert_includes File.read(again), %("x")

    # In the same second.
    File.write(file, "]")
    waiting.change { nil }
    assert_equal 3, waiting.damaged.size
    refute_equal whole, File.read(file)
    File.delete(*waiting.damaged)
    assert_empty waiting.damaged
  end

  def test_only_its_owner_can_read_it
    old = File.umask(0)
    FileUtils.mkdir_p(dir)
    File.chmod(0o777, dir)
    keep
    modes = Dir.glob("#{dir}/**/*").to_h { |f| [f.delete_prefix("#{dir}/"), File.stat(f).mode & 0o777] }
    assert_equal({ "lock" => 0o600, "requests.json" => 0o600, "code" => 0o700, "code/#{@code.digest}" => 0o600 }, modes)
    assert_equal 0o700, File.stat(dir).mode & 0o777
  ensure
    File.umask(old)
  end

  def test_a_directory_that_is_a_link_is_not_used
    elsewhere = File.join(@tmp, "elsewhere")
    FileUtils.mkdir_p([elsewhere, File.dirname(dir)])
    File.symlink(elsewhere, dir)
    assert_raises(Wf::Waiting::Error) { keep }
    assert_empty Dir.children(elsewhere)
  end

  def test_a_change_that_raises_changes_nothing
    keep
    before = File.read(file)
    assert_raises(RuntimeError) do
      waiting.change do |requests|
        requests.clear
        raise "midway"
      end
    end
    assert_equal before, File.read(file)
    assert_equal %w[code lock requests.json], Dir.children(dir).sort
  end

  def test_a_lock_that_is_never_let_go_is_not_waited_for_forever
    keep
    File.open(File.join(dir, "lock")) do |held|
      held.flock(File::LOCK_EX)
      assert_raises(Wf::Waiting::Error) { Wf::Waiting.new(@env, clock: @clock, patience: 0.05).change { flunk } }
    end
    assert_equal :waiting, keep
  end

  # -- asked anew (15) --

  def code(text) = Wf::Bundle.new("workflow.rb" => "#{HELLO}# #{text}\n")
  # Each request: how it ended, then its runs, [request, state] each.
  def shape = waiting.requests.map { |r| [r["ended"], *r["runs"].map { |run| run.values_at("request", "state") }] }
  def sent = waiting.requests.each { |r| waiting.sent(r, @clock.now.utc.iso8601) }

  def test_a_run_refused_at_newer_code_moves_those_waiting_in_its_directory
    keep("one")
    keep("two", inputs: { "pr" => "42" }, asked_by: { "role" => "dev", "run" => "r-77c0" })
    keep("elsewhere", dir: "/src/beta")
    keep("another project's", root: "/roots/beta", project: "example/app")
    assert_equal :asked, keep("three", bundle: code("newer"))
    assert_equal [[nil, %w[one outdated], %w[two outdated], %w[elsewhere waiting]], [nil, ["another project's", "waiting"]],
                  [nil, %w[three waiting], %w[one waiting], %w[two waiting]]], shape
    old, _, new = waiting.requests
    assert_equal old["runs"][1].except("id", "state"), new["runs"][2].except("id", "state")
    assert_equal %w[w-1 w-2 w-3], new["runs"].map { |r| r["id"] }
    assert_equal code("newer").bytes, waiting.bundle(new["digest"]).bytes
  end

  def test_a_request_left_with_no_run_ends_as_out_of_date
    keep("one")
    @clock.sleep(60)
    assert_equal :asked, keep("one", bundle: code("newer"))
    assert_equal [["outdated", %w[one outdated]], [nil, %w[one waiting]]], shape
    assert_equal "2026-12-11T09:01:00Z", waiting.requests[0]["ended_at"]
    assert_nil waiting.requests[1]["sent_at"]
  end

  # It's one started already, by whoever trusted its code.
  def test_one_being_started_does_not_move
    keep("one")
    set("starting")
    keep("two", bundle: code("newer"))
    assert_equal [[nil, %w[one starting]], [nil, %w[two waiting]]], shape
  end

  def test_moving_asks_about_no_run_declined_at_that_code
    keep("one", bundle: code("newer"))
    waiting.decline!(waiting.requests[0], { "hook" => "github" }) { true }
    keep("one")
    keep("two", bundle: code("newer"))
    assert_equal [["declined", %w[one declined]], ["outdated", %w[one outdated]], [nil, %w[two waiting]]], shape
  end

  # Ten is ten: the one typed again isn't one more.
  def test_a_run_that_moves_is_not_one_more_of_ten
    10.times { |n| keep("run #{n}") }
    assert_equal :full, keep("another", bundle: code("newer"))
    assert_equal 1, waiting.requests.size
    assert_equal :asked, keep("run 3", bundle: code("newer"))
    assert_equal %w[outdated] * 10 + %w[waiting] * 10, each_run.map { |r| r["state"] }
    assert_equal "run 3", waiting.requests[1]["runs"][0]["request"]
  end

  # Going back and forth between two versions adds nothing to either's item.
  def test_a_run_that_moves_back_is_the_one_it_was
    keep("elsewhere", dir: "/src/beta")
    keep("elsewhere too", dir: "/src/gamma", bundle: code("newer"))
    3.times do
      keep("one")
      keep("one", bundle: code("newer"))
    end
    assert_equal [[nil, %w[elsewhere waiting], %w[one outdated]], [nil, ["elsewhere too", "waiting"], %w[one waiting]]], shape
  end

  # -- ten a day --

  # Sends every request that isn't sent yet; whether each may be.
  def send_all = waiting.requests.reject { |r| r["sends"] }.map { |r| waiting.sending(r) }
  def hours(n) = @clock.sleep(n * 60 * 60)

  # Somebody (an agent) that goes on editing the workflow and running it.
  def test_ten_requests_a_day_are_sent_for_a_project_however_they_come_about
    4.times { |n| keep("one", bundle: code(n)) && send_all }
    3.times { |n| keep("one", root: "/roots/clone #{n}", dir: "/src/clone #{n}") && send_all }
    3.times do |n|
      keep("one", dir: "/src/wt #{n}", bundle: code("wt #{n}"))
      send_all
      waiting.decline!(waiting.requests.last, { "hook" => "github" }) { true }
    end
    before = waiting.requests
    assert_equal 10, before.sum { |r| r["sends"].size }
    assert_equal :limit, keep("one", bundle: code("newer"))
    assert_equal :limit, keep("two", root: "/roots/fresh", dir: "/src/fresh")
    assert_equal before, waiting.requests, "nothing of it is kept"
    # A run of a request that's out is only added to it.
    assert_equal :added, keep("two", bundle: code(3))
    assert_equal :asked, keep("one", root: "/roots/beta", project: "example/app")
    assert_equal [:counted], send_all
    hours 25
    assert_equal :asked, keep("one", bundle: code("newer"))
    assert_equal [:counted], send_all
  end

  # Several projects' runs refused before a hook has had its turn.
  def test_those_kept_and_not_sent_yet_wait_for_their_turn
    12.times { |n| assert_equal :asked, keep("one", root: "/roots/#{n}") }
    assert_equal [:counted] * 10 + [nil, nil], send_all
    assert_equal :limit, keep("two", root: "/roots/11"), "nor are more added to those"
    hours 23
    assert_equal [nil, nil], send_all
    hours 2
    assert_equal [:counted] * 2, send_all
  end

  def test_a_request_several_hooks_send_counts_once
    12.times { |n| keep("one", root: "/roots/#{n}") }
    request = waiting.requests[0]
    assert_equal [:counted, true, true], Array.new(3) { waiting.sending(request) }
    waiting.sent(request, @clock.now.utc.iso8601)
    assert_equal 1, waiting.requests[0]["sends"].size
    assert_equal [:counted] * 9 + [nil] * 2, send_all
    # Sent again, its item being deleted, it's one more.
    assert_nil waiting.sending(request, again: true)
    hours 25
    assert_equal :counted, waiting.sending(request, again: true)
    assert_equal ["2026-12-11T09:00:00Z", "2026-12-12T10:00:00Z"], waiting.requests[0]["sends"]
    assert_equal "2026-12-12T10:00:00Z", waiting.requests[0]["sent_at"], "and has 7 days again"
  end

  def test_one_that_did_not_go_out_after_all_does_not_count
    keep("one")
    request = waiting.requests[0]
    waiting.sending(request)
    waiting.unsent(request)
    assert_nil waiting.requests[0]["sends"]
    assert_equal :counted, waiting.sending(request)
  end

  # Waiting runs whose code changed stay where they are: to be trusted in wf.
  def test_past_the_limit_no_waiting_run_moves
    10.times { |n| keep("one", bundle: code(n)) && send_all }
    assert_equal :limit, keep("two", bundle: code(10))
    assert_equal %w[one waiting], shape.last.last
  end

  def resend(request, code, ends: nil, may: true) = waiting.resend(request, code, ends: ends) { may }

  def test_resending_opens_another_request_at_the_same_code_or_newer
    keep("one")
    keep("two")
    old = waiting.requests[0]
    assert resend(old, { "w-1" => @code, "w-2" => code("newer") }, ends: "edited")
    assert_equal [["edited", %w[one outdated], %w[two outdated]], [nil, %w[one waiting]], [nil, %w[two waiting]]], shape
    assert_equal [@code.digest, @code.digest, code("newer").digest], waiting.requests.map { |r| r["digest"] }
    assert_equal 3, waiting.requests.map { |r| r["id"] }.uniq.size
  end

  def test_resending_some_leaves_the_others
    keep("one")
    keep("two")
    assert resend(waiting.requests[0], { "w-2" => code("newer") })
    assert_equal [[nil, %w[one waiting], %w[two outdated]], [nil, %w[two waiting]]], shape
  end

  # One kept since could be lost.
  def test_a_request_that_is_not_as_it_was_seen_is_not_resent
    keep("one")
    seen = waiting.requests[0]
    keep("two")
    refute resend(seen, { "w-1" => @code }, ends: "edited")
    refute resend(waiting.requests[0], { "w-1" => @code, "w-2" => @code }, ends: "edited", may: false)
    set("starting")
    refute resend(waiting.requests[0], { "w-1" => @code, "w-2" => @code }, ends: "edited")
    assert_equal [[nil, %w[one starting], %w[two waiting]]], shape
  end

  def test_nor_one_with_nothing_to_ask_anew
    keep("one")
    refute resend(waiting.requests[0], {}, ends: "outdated")
    keep("one", dir: "/src/beta", bundle: code("newer"))
    waiting.decline!(waiting.requests[1], { "hook" => "github" }) { true }
    keep("two", dir: "/src/beta")
    waiting.change { |requests| requests[0]["runs"][1].merge!("request" => "one") }
    set("outdated")
    refute resend(waiting.requests[0], { "w-2" => code("newer") }, ends: "outdated")
    assert_equal [nil, %w[one outdated], %w[one waiting]], shape[0]
  end

  def test_resending_is_kept_to_ten_a_day
    keep("one")
    10.times do |n|
      send_all
      assert_equal(n == 9 ? :often : true, resend(waiting.requests.last, { "w-1" => @code }, ends: "edited"))
    end
    assert_equal [nil, %w[one waiting]], shape.last
    hours 25
    assert_equal true, resend(waiting.requests.last, { "w-1" => @code }, ends: "edited")
  end

  # Its item deleted on the service, say: it's sent again (Kinds::Trust).
  def test_a_run_moved_to_a_request_that_is_open_refuses_it_again
    keep("elsewhere", dir: "/src/beta", bundle: code("newer"))
    keep("one")
    @clock.sleep(60)
    assert_equal true, resend(waiting.requests[1], { "w-1" => code("newer") }, ends: "outdated")
    assert_equal "2026-12-11T09:01:00Z", waiting.requests[0]["refused_at"]
  end
end

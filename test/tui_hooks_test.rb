# frozen_string_literal: true

require "test_helper"
require "wf/tui"

# Inbox hooks 12: the TUI's top line says a hook is failing, and a newly
# ignored reply shows once as the notice.
class TuiHooksTest < Minitest::Test
  include WfTestHelpers

  F = Wf::Tui::Frame
  A = Wf::Tui::App
  NOW = Time.utc(2026, 12, 10, 9, 30, 0)
  MALLORY = "ignored: mallory on r-3f2a (not on the whitelist)"

  def machine(**kw) = A::Machine.new(**kw)
  def poll(a, machine, **kw) = a.update(A::Poll.new(entries: [], now: NOW, machine: machine, **kw))
  def app(machine = nil, **kw) = poll(A.new(owner_key_id: "k1", state_dir: "/state/wf"), machine, **kw)
  def top(a, width: 80) = F.build(a, width: width, height: 10).first
  def bottom(a, width: 80) = F.build(a, width: width, height: 10).last.rstrip

  def entry(author = "mallory", run: "r-3f2a", at: "2026-12-10T09:29:00Z")
    { "key" => "#{run}:4@acme/storefront", "author" => author, "why" => "not on the whitelist", "at" => at, "run" => run }
  end

  # The top line

  def test_one_failing_hook
    a = app(machine(hooks_failing: ["fizzy"]), live: 1)
    assert_equal "wf  owner k1  /state/wf  hook fizzy failing: wf hooks  live 1", top(a).rstrip
  end

  def test_two_failing_hooks
    assert top(app(machine(hooks_failing: %w[fizzy github]))).rstrip.end_with?("  2 hooks failing: wf hooks")
  end

  def test_narrow_cuts_the_start_for_the_note
    line = top(app(machine(hooks_failing: ["fizzy"]), live: 1), width: 40)
    assert_equal "wf  owner   hook fizzy failing: wf hooks", line
  end

  def test_the_note_sits_among_the_others
    a = app(machine(hooks_failing: ["fizzy"], version: "0.3.0"), untrusted: "abc")
    assert top(a, width: 200).rstrip.end_with?(
      "  daemon wf 0.3.0: wf daemon restart  hook fizzy failing: wf hooks  #{F::UNTRUSTED}"
    )
  end

  def test_no_hook_failing_no_note
    refute_includes top(app(machine)), "hook"
    refute_includes top(app), "hook"
  end

  # The notice

  def test_a_new_ignored_reply_shows_once
    a = poll(app(machine), machine(ignored: [entry]))
    assert_equal MALLORY, a.notice
    assert_equal MALLORY, bottom(a)
    a = poll(a.update(:ack), machine(ignored: [entry]))
    assert_nil a.notice
    assert_equal F::HELP, bottom(a)
  end

  def test_it_stays_until_a_key_over_later_polls
    a = poll(app(machine), machine(ignored: [entry]))
    a = poll(a, machine(ignored: [entry]))
    assert_equal MALLORY, a.notice
    assert_nil a.update(:down).notice
  end

  def test_replies_ignored_before_the_tui_started_are_not_shown
    a = app(machine(ignored: [entry]))
    assert_nil a.notice
    a = poll(a, machine(ignored: [entry, entry("trudy")]))
    assert_equal "ignored: trudy on r-3f2a (not on the whitelist)", a.notice
  end

  def test_nor_when_the_first_polls_could_not_read_the_hooks
    a = poll(poll(app(nil), machine(ignored: nil)), machine(ignored: [entry]))
    assert_nil a.notice
    assert_equal "ignored: trudy on r-3f2a (not on the whitelist)", poll(a, machine(ignored: [entry, entry("trudy")])).notice
  end

  def test_a_hooks_read_that_fails_for_a_while_repeats_nothing
    a = app(machine(ignored: [entry]))
    a = poll(poll(a, machine(ignored: nil)), machine(ignored: []))
    assert_nil poll(a, machine(ignored: [entry])).notice
  end

  def test_several_at_once_show_in_turn
    both = machine(ignored: [entry, entry("trudy")])
    a = poll(app(machine), both)
    assert_equal MALLORY, a.notice
    a = poll(a.update(:ack), both)
    assert_equal "ignored: trudy on r-3f2a (not on the whitelist)", a.notice
    assert_nil poll(a.update(:ack), both).notice
  end

  def test_it_waits_for_another_notice_and_for_an_open_form
    said = app(machine).with(notice: "replied r-1")
    a = poll(said, machine(ignored: [entry]))
    assert_equal "replied r-1", a.notice
    assert_equal MALLORY, poll(a.update(:ack), machine(ignored: [entry])).notice

    a = poll(app(machine).update("S"), machine(ignored: [entry]))
    assert_nil a.notice
    assert_equal MALLORY, poll(a.update(:escape), machine(ignored: [entry])).notice
  end

  def test_it_waits_for_an_error_to_go
    a = poll(app(machine), machine(ignored: [entry]), error: "boom")
    assert_nil a.notice
    assert_equal MALLORY, poll(a, machine(ignored: [entry])).notice
  end

  # What the CLI reads on each poll

  def with_hooks(*names)
    with_tmp do |dir|
      env = { "XDG_CONFIG_HOME" => File.join(dir, "config"), "XDG_STATE_HOME" => File.join(dir, "state"), "HOME" => dir }
      config(env, names.map { |n| %([hooks.#{n}]\nadapter = "a"\nwhitelist = ["octocat"]\n) }.join)
      yield env
    end
  end

  def config(env, text)
    path = Wf::Config.path(env)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, text)
  end

  def state(env, name, text)
    FileUtils.mkdir_p(Wf::Hooks::State.dir(env))
    File.write(Wf::Hooks::State.path(name, env), text.is_a?(String) ? text : JSON.generate(text))
  end

  # Without held, the runs the daemon holds: that is tui_detach_cli_test's.
  def read(env, cwd: env["HOME"])
    Wf::CLI.new(env: env, cwd: cwd, out: StringIO.new, err: StringIO.new, clock: Wf::FakeClock.new)
           .send(:tui_machine).with(held: nil)
  end

  def test_the_machine_has_the_failing_hooks_and_every_hooks_ignored_replies_oldest_first
    with_hooks("github", "fizzy") do |env|
      late = entry("trudy", at: "2026-12-10T09:30:00Z")
      state(env, "github", "ignored" => [late].map { |i| i.except("run") })
      state(env, "fizzy", "error" => "exit 1", "failing_since" => "2026-12-10T09:00:00Z", "ignored" => [entry.except("run")])
      assert_equal machine(hooks_failing: ["fizzy"], ignored: [entry, late].map { |i| i.merge("run" => "r-3f2a@acme/storefront") }), read(env)
    end
  end

  # The run is named as the inbox names it: plain for this project's, with
  # the project (and #2, when two share a name) for another's.
  def test_an_ignored_replys_run_is_named_as_in_the_inbox
    with_hooks("github") do |env|
      here = File.join(env["HOME"], "here")
      FileUtils.mkdir_p(here)
      home = Wf::Project.resolve(cwd: here, env: env)
      roots = { home.name => home.state_root, "beta" => File.join(env["HOME"], "b1"), "beta#2" => File.join(env["HOME"], "b2") }
      roots.each { |name, root| note(env, name.delete_suffix("#2"), root) }
      ignored = roots.keys.map { |name| entry.merge("key" => "r-3f2a:4@#{name}") }
      items = roots.to_h { |name, root| ["r-3f2a:4@#{name}", { "root" => root }] }
      state(env, "github", "items" => items, "ignored" => ignored)
      assert_equal %w[r-3f2a r-3f2a@beta r-3f2a@beta#2], read(env, cwd: here).ignored.map { |i| i["run"] }
    end
  end

  # An item that went out under the state root's other path (a mount) is
  # still this project's.
  def test_an_ignored_replys_run_is_found_by_its_roots_other_path
    with_hooks("github") do |env|
      here = File.join(env["HOME"], "here")
      FileUtils.mkdir_p(here)
      home = Wf::Project.resolve(cwd: here, env: env)
      note(env, home.name, home.state_root)
      mount = File.join(env["HOME"], "a-mount")
      File.symlink(home.state_root, mount)
      state(env, "github", "items" => { "r-3f2a:4@here" => { "root" => mount } },
                           "ignored" => [entry.merge("key" => "r-3f2a:4@here")])
      assert_equal ["r-3f2a"], read(env, cwd: here).ignored.map { |i| i["run"] }
    end
  end

  def test_a_deleted_remote_item_is_a_notice_without_an_author
    gone = entry.merge("author" => nil, "why" => "remote item deleted; no longer tracked")
    assert_equal "r-3f2a: remote item deleted; no longer tracked", poll(app(machine), machine(ignored: [gone])).notice
  end

  def test_the_notice_names_the_run_as_the_inbox_does
    other = entry.merge("run" => "r-3f2a@beta")
    assert_equal "ignored: mallory on r-3f2a@beta (not on the whitelist)", poll(app(machine), machine(ignored: [other])).notice
  end

  def note(env, name, root)
    FileUtils.mkdir_p(File.join(root, "runs"))
    Wf::Projects.new(env).note(Struct.new(:name, :state_root, :checkout).new(name, root, root))
  end

  def test_a_question_not_forwarded_is_not_the_hook_failing
    with_hooks("github") do |env|
      state(env, "github", "not_forwarded" => { "r-1:2@notes" => "no repo for notes" })
      assert_equal machine, read(env)
    end
  end

  def test_no_hooks_reads_nothing_not_even_a_left_over_state
    with_hooks do |env|
      state(env, "fizzy", "error" => "exit 1")
      assert_equal machine, read(env)
    end
  end

  def test_a_state_file_that_cannot_be_read_shows_nothing
    with_hooks("github") do |env|
      assert_equal machine, read(env)
      ["", "{", "[1]", "\xFF", { "ignored" => "x" }, { "ignored" => [1, nil] }].each do |bad|
        state(env, "github", bad)
        assert_equal machine, read(env), bad.inspect
      end
      FileUtils.rm(Wf::Hooks::State.path("github", env))
      FileUtils.mkdir(Wf::Hooks::State.path("github", env))
      assert_equal machine, read(env)
    end
  end

  # What can't be placed shows as its key has it.
  def test_an_entry_whose_item_is_malformed_still_shows
    with_hooks("github", "fizzy") do |env|
      state(env, "fizzy", "error" => "exit 1")
      ["x", { "r-3f2a:4@acme/storefront" => "x" }, {}].each do |items|
        state(env, "github", "items" => items, "ignored" => [entry.except("run"), { "at" => "2026-12-10T09:31:00Z" }])
        got = read(env)
        assert_equal [["fizzy"], ["r-3f2a@acme/storefront", ""]], [got.hooks_failing, got.ignored.map { |i| i["run"] }]
      end
    end
  end

  def test_a_config_error_shows_nothing
    with_hooks do |env|
      config(env, "[hooks.github]\n")
      assert_equal machine(ignored: nil), read(env)
    end
  end
end

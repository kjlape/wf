# frozen_string_literal: true

require "test_helper"

# Inbox hooks 01: `wf hooks` lists each configured hook and where its adapter
# resolved: an absolute path, else PATH, else wf's own adapters/ (P7).
class HooksCommandTest < Minitest::Test
  include WfTestHelpers

  def with_env
    with_tmp do |dir|
      env = { "XDG_CONFIG_HOME" => File.join(dir, "config"), "XDG_STATE_HOME" => File.join(dir, "state"),
              "HOME" => dir, "PATH" => File.join(dir, "bin") }
      yield env, dir
    end
  end

  def config(env, text)
    path = Wf::Config.path(env)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, text)
  end

  def executable(path, mode: 0o755)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "#!/bin/sh\n")
    File.chmod(mode, path)
    path
  end

  # Runs `wf hooks` through the CLI, with bundled adapters in `bundled`.
  def wf(env, *args, bundled: File.join(env["HOME"], "no-adapters"), clock: Wf::FakeClock.new)
    out = StringIO.new
    err = StringIO.new
    code = Wf::CLI.start(["hooks", *args], env: env, out: out, err: err, hooks_bundled: bundled, clock: clock)
    [code, out.string, err.string]
  end

  def hook(name, adapter) = %([hooks.#{name}]\nadapter = "#{adapter}"\nwhitelist = ["octocat"]\n)

  def test_no_hooks_says_where_to_add_one
    with_env do |env, _|
      code, out, err = wf(env)
      assert_equal 0, code
      assert_equal "", err
      assert_equal <<~TEXT, out
        wf: no hooks configured in ~/config/wf/config.toml
        wf: to add one, see "Inbox hooks" in wf's README
      TEXT
      assert_includes File.read(File.join(Wf::ROOT, "README.md")), "\n## Inbox hooks\n"
    end
  end

  def test_a_hook_resolved_on_path_and_one_not_found
    with_env do |env, dir|
      executable(File.join(dir, "bin", "wf-hook-github"))
      config(env, hook("github", "wf-hook-github") + hook("fizzy-board", "wf-hook-fizzy"))
      code, out, err = wf(env)
      assert_equal 0, code
      assert_equal "", err
      assert_equal <<~TEXT, out
        github       wf-hook-github  ~/bin/wf-hook-github       never polled
        fizzy-board  wf-hook-fizzy   adapter not found on PATH  never polled
      TEXT
    end
  end

  def test_a_hook_resolved_to_the_bundled_adapters
    with_env do |env, dir|
      bundled = File.join(dir, "adapters")
      found = executable(File.join(bundled, "fizzy", "wf-hook-fizzy"))
      config(env, hook("fizzy", "wf-hook-fizzy"))
      _, out, = wf(env, bundled: bundled)
      assert_equal "fizzy  wf-hook-fizzy  ~/adapters/fizzy/wf-hook-fizzy  never polled\n", out

      # The owner's own copy on PATH wins.
      executable(File.join(dir, "bin", "wf-hook-fizzy"))
      _, out, = wf(env, bundled: bundled)
      assert_equal "fizzy  wf-hook-fizzy  ~/bin/wf-hook-fizzy  never polled\n", out
      assert_equal found, Wf::Hooks.resolve("wf-hook-fizzy", env.merge("PATH" => ""), bundled: bundled)
    end
  end

  def test_a_config_error_exits_1
    with_env do |env, _|
      config(env, %([hooks.github]\nadapter = "a"\nwhitelist = []\n))
      code, out, err = wf(env)
      assert_equal 1, code
      assert_equal "", out
      assert_match(/\Awf: .*config\.toml:3: whitelist must be a non-empty list of strings\n\z/, err)
    end
  end

  def test_the_usage_says_a_pass_sends_questions_and_steps
    poll = Wf::Hooks::Command::USAGE.split("wf hooks poll").last
    assert_match(/questions/, poll)
    assert_match(/steps/, poll)
  end

  def test_an_unknown_subcommand_is_a_usage_error
    with_env do |env, _|
      code, _, err = wf(env, "frob")
      assert_equal 64, code
      assert_match(/usage:\n  wf hooks /, err)
    end
  end

  def test_resolve
    with_tmp do |dir|
      bundled = File.join(dir, "adapters")
      env = { "PATH" => [File.join(dir, "a"), File.join(dir, "b")].join(File::PATH_SEPARATOR) }
      executable(File.join(dir, "a", "plain"), mode: 0o644)
      second = executable(File.join(dir, "b", "plain"))
      absolute = executable(File.join(dir, "elsewhere", "mine"))
      not_exec = executable(File.join(dir, "elsewhere", "theirs"), mode: 0o644)
      executable(File.join(bundled, "lib", "wf_hook.rb"), mode: 0o644)
      FileUtils.mkdir_p(File.join(dir, "a", "dir-adapter"))

      assert_equal second, Wf::Hooks.resolve("plain", env, bundled: bundled), "first executable on PATH"
      assert_equal absolute, Wf::Hooks.resolve(absolute, env, bundled: bundled)
      assert_nil Wf::Hooks.resolve(not_exec, env, bundled: bundled)
      assert_nil Wf::Hooks.resolve("wf_hook.rb", env, bundled: bundled), "not executable"
      assert_nil Wf::Hooks.resolve("dir-adapter", env, bundled: bundled), "a directory"
      assert_nil Wf::Hooks.resolve("elsewhere/mine", env.merge("PATH" => dir), bundled: bundled), "relative with a slash"
      assert_nil Wf::Hooks.resolve("missing", {}, bundled: File.join(dir, "none"))
    end
  end

  # Slice 11: each hook's health, read from its state file.
  NOW = Wf::FakeClock.new.now # 2026-11-16 22:00:00 UTC

  def state(env, name, data)
    path = Wf::Hooks::State.path(name, env)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, JSON.generate(data))
  end

  def ago(seconds) = (NOW - seconds).utc.iso8601

  def local_hm(iso) = Time.iso8601(iso).localtime.strftime("%H:%M")

  def two_hooks(env, dir)
    executable(File.join(dir, "bin", "wf-hook-github"))
    executable(File.join(dir, "bin", "wf-hook-fizzy"))
    config(env, hook("github", "wf-hook-github") + hook("fizzy", "wf-hook-fizzy"))
  end

  def test_an_ok_hook_shows_its_open_and_held_items_and_last_poll
    with_env do |env, dir|
      two_hooks(env, dir)
      state(env, "github", {
              "last_poll" => ago(12),
              "items" => {
                "r-3f2a:2@acme/storefront" => { "ref" => "1" },
                "r-3f2a:4@acme/storefront" => { "ref" => "2", "pending" => { "text" => "yes" } },
                "r-9b1c:1@example/app" => { "ref" => "3", "closed_at" => ago(60) }
              }
            })
      code, out, err = wf(env)
      assert_equal 0, code, err
      assert_equal <<~TEXT, out
        github  wf-hook-github  ~/bin/wf-hook-github  ok  2 open, 1 held, last poll 12s ago
        fizzy   wf-hook-fizzy   ~/bin/wf-hook-fizzy   never polled
      TEXT
    end
  end

  def test_a_failing_hook_shows_since_when_and_why_and_exits_1
    with_env do |env, dir|
      two_hooks(env, dir)
      state(env, "github", { "last_poll" => ago(30), "items" => {} })
      since = ago(18 * 60)
      state(env, "fizzy", { "last_poll" => ago(20 * 60), "error" => "exit 1: fizzy: not authenticated",
                            "failing_since" => since })
      code, out, err = wf(env)
      assert_equal 1, code
      assert_equal "", err
      assert_equal <<~TEXT, out
        github  wf-hook-github  ~/bin/wf-hook-github  ok  0 open, last poll 30s ago
        fizzy   wf-hook-fizzy   ~/bin/wf-hook-fizzy   failing since #{local_hm(since)}: exit 1: fizzy: not authenticated
      TEXT
    end
  end

  def test_a_failing_hook_since_an_earlier_day_shows_the_date
    with_env do |env, dir|
      two_hooks(env, dir)
      since = ago(3 * 86_400)
      state(env, "fizzy", { "error" => "no result in 60s", "failing_since" => since })
      _, out, = wf(env)
      at = Time.iso8601(since).localtime.strftime("%Y-%m-%d %H:%M")
      assert_includes out, "failing since #{at}: no result in 60s\n"
    end
  end

  def test_refused_questions_are_listed_under_an_ok_hook_and_exit_0
    with_env do |env, dir|
      two_hooks(env, dir)
      state(env, "github", {
              "last_poll" => ago(5),
              "not_forwarded" => {
                "r-3f2a:2@acme/storefront" => "no repo for acme/storefront",
                "r-4c5d:1@acme/storefront" => "no repo for acme/storefront",
                "r-77aa:1@example/app" => "no repo for example/app",
                "r-88bb:1@example/lib" => "no repo for example/lib"
              }
            })
      state(env, "fizzy", { "last_poll" => ago(5) })
      code, out, err = wf(env)
      assert_equal 0, code, err
      assert_equal <<~TEXT, out
        github  wf-hook-github  ~/bin/wf-hook-github  ok  0 open, last poll 5s ago
          not forwarded: r-3f2a@acme/storefront (no repo for acme/storefront)
          not forwarded: r-4c5d@acme/storefront (no repo for acme/storefront)
          not forwarded: r-77aa@example/app (no repo for example/app)
        fizzy   wf-hook-fizzy   ~/bin/wf-hook-fizzy   ok  0 open, last poll 5s ago
      TEXT
    end
  end

  # Trust and step hooks 13: the runs that wait for their workflow to be
  # trusted, under each hook that sends trust requests.
  def test_the_first_three_runs_waiting_for_trust_are_listed_under_a_hook_that_sends_them
    with_env do |env, dir|
      config(env, "#{hook("github", "a")}sends = [\"trust\"]\n#{hook("fizzy", "b")}")
      list = -> { wf(env)[1].lines(chomp: true).map { |l| l[/  .*/] if l.start_with?("  ") }.compact }
      FileUtils.mkdir_p(elsewhere = File.join(dir, "elsewhere"))
      refuse = lambda do |request, ago, code: HELLO, workflow: "fix", at: dir|
        Wf::Waiting.new(env, clock: Wf::FakeClock.new(NOW - ago))
                   .keep(root: "/r", project: "acme/storefront", dir: at, workflow: workflow, request: request, inputs: {},
                         bundle: Wf::Bundle.new("workflow.rb" => code))
      end
      assert_empty list.call
      refute Dir.exist?(Wf::Waiting.dir(env)), "listing writes nothing"

      trusted = Wf::Bundle.new("workflow.rb" => "# trusted\n")
      refuse.call("for the daemon to start", 9000, code: trusted.main, at: elsewhere)
      Wf::Trust.from_env(env).trust!(trusted.digest)
      refuse.call("rename the export menu", 7200)
      refuse.call("by hand", 7200)
      Wf::Waiting.new(env, clock: Wf::FakeClock.new(NOW)).change { |r| r[1]["runs"][1]["state"] = "withdrawn" }
      refuse.call("two\n\nlines \u202E #{"x" * 200}", 60)
      refuse.call("a", 12, workflow: "e\u0000")
      refuse.call("the fourth", 5)
      assert_equal ["  waiting for trust: fix \"rename the export menu\" (acme/storefront), 2h ago",
                    "  waiting for trust: fix \"two lines <U+202E> #{"x" * 187}…\" (acme/storefront), 1m ago",
                    "  waiting for trust: e<U+0000> \"a\" (acme/storefront), 12s ago"], list.call
      code, out, = wf(env)
      assert_equal 0, code
      assert_match(/\Agithub .*\n(  waiting for trust: .*\n){3}fizzy .*\n\z/, out)
    end
  end

  def test_damaged_waiting_runs_are_said
    with_env do |env, dir|
      two_hooks(env, dir)
      FileUtils.mkdir_p(Wf::Waiting.dir(env), mode: 0o700)
      File.write(path = File.join(Wf::Waiting.dir(env), "requests.json"), "{")
      code, out, = wf(env)
      assert_equal 0, code
      assert_equal "wf: ~/state/wf/waiting/requests.json is damaged, so the runs it kept wait no more; delete it once you have looked",
                   out.lines.last.chomp
      File.write(path, %({"requests": []}))
      refute_includes wf(env)[1], "damaged"
    end
  end

  def test_an_unreadable_state_file_is_never_polled
    with_env do |env, dir|
      two_hooks(env, dir)
      path = Wf::Hooks::State.path("github", env)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, "{not json")
      code, out, = wf(env)
      assert_equal 0, code
      assert_match(/\Agithub .* never polled$/, out.lines.first)
    end
  end

  # 03 adds the state's `ignored` ([{key, author, why, at}], the last 20);
  # until then a state without the reader shows no ignored lines.
  IgnoringState = Struct.new(:error, :failing_since, :last_poll, :items, :not_forwarded, :ignored)

  def test_the_last_three_ignored_replies_are_listed
    ignored = [
      { "key" => "r-1111:1@example/app", "author" => "eve", "why" => "not on the whitelist", "at" => ago(3600) },
      { "key" => "r-3f2a:2@acme/storefront", "author" => "octocat", "why" => "an answer was already taken",
        "at" => ago(600) },
      { "key" => "r-3f2a:2@acme/storefront", "author" => "mallory", "why" => "not on the whitelist", "at" => ago(240) },
      { "key" => "r-3f2a:4@acme/storefront", "author" => "mallory", "why" => "not on the whitelist", "at" => ago(9) }
    ]
    health = Wf::Hooks::Health.new(IgnoringState.new(nil, nil, ago(5), {}, {}, ignored), now: NOW)
    assert_equal [
      "ignored: octocat on r-3f2a@acme/storefront (an answer was already taken), 10m ago",
      "ignored: mallory on r-3f2a@acme/storefront (not on the whitelist), 4m ago",
      "ignored: mallory on r-3f2a@acme/storefront (not on the whitelist), 9s ago"
    ], health.notes
    assert_empty Wf::Hooks::Health.new(Wf::Hooks::State.new({}), now: NOW).notes
  end

  def test_a_deleted_remote_item_is_listed_and_no_longer_open
    state = Wf::Hooks::State.new({ "last_poll" => ago(5) })
    state.forwarded!("r-3f2a:2@acme/storefront", root: "/r", ref: "x", url: "u", at: ago(600))
    state.gone!("r-3f2a:2@acme/storefront", at: ago(240))
    health = Wf::Hooks::Health.new(state, now: NOW)
    assert_equal ["r-3f2a@acme/storefront: remote item deleted; no longer tracked, 4m ago"], health.notes
    assert_equal "ok  0 open, last poll 5s ago", health.detail
  end

  def test_the_daemon_status_summary
    assert_equal "ok", Wf::Hooks::Health.new(Wf::Hooks::State.new({ "last_poll" => ago(1) }), now: NOW).summary
    assert_equal "never polled", Wf::Hooks::Health.new(Wf::Hooks::State.new({}), now: NOW).summary
    failing = Wf::Hooks::State.new({ "error" => "x", "failing_since" => ago(60) })
    assert_equal "failing since #{local_hm(ago(60))}", Wf::Hooks::Health.new(failing, now: NOW).summary
    refused = Wf::Hooks::State.new({ "last_poll" => ago(1), "not_forwarded" => { "r-1:1@a" => "no repo for a" } })
    assert_equal "ok", Wf::Hooks::Health.new(refused, now: NOW).summary
  end

  def test_the_real_bundled_dir_is_wfs_own_adapters_and_ships_in_the_gem
    assert_equal File.join(Wf::ROOT, "adapters"), Wf::Hooks::BUNDLED
    files = Dir.chdir(Wf::ROOT) { Gem::Specification.load("wf.gemspec").files }
    assert_includes files, "adapters/PROTOCOL.md"
    assert_includes files, "adapters/lib/wf_hook.rb"
  end
end

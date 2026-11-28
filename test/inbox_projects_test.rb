# frozen_string_literal: true

require "test_helper"
require "support/acceptance"
require "wf/tui"

# Decoupling 06: one inbox across projects. Each project's runs stay in its
# own state root; the inbox and the TUI read every noted root, and an action
# on an entry goes to that entry's root.
class InboxProjectsTest < Minitest::Test
  include WfTestHelpers

  FAILS = <<~RUBY
    script :check, run: "exit 1"
    human :owner

    workflow :fix do
      step :check, by: :check
    end
  RUBY

  def git(dir, *args)
    out, err, st = Open3.capture3(AcceptanceRun::GIT_ENV, "git", "-C", dir, *args)
    raise err unless st.success?

    out
  end

  def project(tmp, name)
    dir = File.join(tmp, name)
    FileUtils.mkdir_p(dir)
    git(dir, "init", "--quiet", "--initial-branch=main")
    File.write(File.join(dir, "workflow.rb"), FAILS)
    git(dir, "add", "-A")
    git(dir, "commit", "--quiet", "-m", "init")
    dir
  end

  def wf(dir, env, *args)
    out = StringIO.new
    err = StringIO.new
    code = Wf::CLI.start(args, env: env, cwd: dir, out: out, err: err, clock: Wf::FakeClock.new,
                               adapter: Wf::Adapters::Fake.new({}, clock: Wf::FakeClock.new, post: ->(*) { 0 }))
    [code, out.string, err.string]
  end

  # Two projects, lush and grove, each with one blocked run.
  def two
    with_tmp do |tmp|
      env = { "XDG_STATE_HOME" => File.join(tmp, "state"), "XDG_CONFIG_HOME" => File.join(tmp, "config"),
              "HOME" => tmp, "PATH" => ENV.fetch("PATH") }
      Wf::Trust.from_env(env).trust!(Wf::Loader.digest(FAILS))
      Wf::OwnerKey.init!(Wf::OwnerKey.dir(env))
      lush = project(tmp, "lush")
      grove = project(tmp, "grove")
      assert_equal 1, wf(lush, env, "run", "fix", "one")[0]
      assert_equal 1, wf(grove, env, "run", "fix", "two")[0]
      stores = { "lush" => lush, "grove" => grove }.transform_values do |dir|
        Wf::Store.new(Wf::Project.resolve(cwd: dir, env: env).state_root, clock: Wf::FakeClock.new)
      end
      yield env, lush, grove, stores
    end
  end

  def test_wf_inbox_lists_both_projects_runs_labeled
    two do |env, lush, _grove, stores|
      code, out, = wf(lush, env, "inbox")
      assert_equal 1, code
      here = stores["lush"].runs.first
      there = stores["grove"].runs.first
      assert_match(/^blocked\s+#{here} /, out)
      assert_match(/^blocked\s+#{there}@grove /, out)
    end
  end

  def test_the_multi_store_routes_reads_and_writes_to_the_runs_root
    two do |env, lush, _grove, stores|
      multi = Wf::Stores.for(Wf::Project.resolve(cwd: lush, env: env), env: env, clock: Wf::FakeClock.new)
      there = stores["grove"].runs.first
      q = "#{there}@grove"
      assert_includes multi.runs, q
      assert_includes multi.runs, stores["lush"].runs.first
      assert_equal stores["grove"].events(there), multi.events(q)
      st, run = multi.route(q)
      assert_equal stores["grove"].root, st.root
      assert_equal there, run

      key = Wf::OwnerKey.load(Wf::OwnerKey.dir(env))
      result = Wf::Tui.submit(multi, Wf::Tui::App::Submit.new(run: q, exit: nil, text: "seen", kind: :dismiss), key)
      assert_kind_of Wf::Actions::Dismiss::Ok, result
      assert_equal "run.dismissed", stores["grove"].events(there).last["type"]
      assert_equal "seen", stores["grove"].blob(stores["grove"].events(there).last.dig("payload", "note_ref"))
      refute File.exist?(stores["lush"].blob_path(stores["grove"].events(there).last.dig("payload", "note_ref")))
    end
  end

  def test_one_project_reads_as_before
    with_tmp do |tmp|
      env = { "XDG_STATE_HOME" => File.join(tmp, "state"), "HOME" => tmp, "PATH" => ENV.fetch("PATH") }
      Wf::Trust.from_env(env).trust!(Wf::Loader.digest(FAILS))
      Wf::OwnerKey.init!(Wf::OwnerKey.dir(env))
      lush = project(tmp, "lush")
      wf(lush, env, "run", "fix", "one")
      here = Wf::Project.resolve(cwd: lush, env: env)
      multi = Wf::Stores.for(here, env: env, clock: Wf::FakeClock.new)
      assert_equal here.state_root, multi.root
      assert_equal 1, multi.runs.size
      refute_includes multi.runs.first, "@"
    end
  end
end

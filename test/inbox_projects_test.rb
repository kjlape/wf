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

  # Two projects, alpha and beta, each with one blocked run.
  def two
    with_tmp do |tmp|
      env = { "XDG_STATE_HOME" => File.join(tmp, "state"), "XDG_CONFIG_HOME" => File.join(tmp, "config"),
              "HOME" => tmp, "PATH" => ENV.fetch("PATH") }
      Wf::Trust.from_env(env).trust!(Wf::Loader.digest(FAILS))
      Wf::OwnerKey.init!(Wf::OwnerKey.dir(env))
      alpha = project(tmp, "alpha")
      beta = project(tmp, "beta")
      assert_equal 1, wf(alpha, env, "run", "fix", "one")[0]
      assert_equal 1, wf(beta, env, "run", "fix", "two")[0]
      stores = { "alpha" => alpha, "beta" => beta }.transform_values do |dir|
        Wf::Store.new(Wf::Project.resolve(cwd: dir, env: env).state_root, clock: Wf::FakeClock.new)
      end
      yield env, alpha, beta, stores
    end
  end

  def test_wf_inbox_lists_both_projects_runs_labeled
    two do |env, alpha, _beta, stores|
      code, out, = wf(alpha, env, "inbox")
      assert_equal 1, code
      here = stores["alpha"].runs.first
      there = stores["beta"].runs.first
      assert_match(/^blocked\s+#{here} /, out)
      assert_match(/^blocked\s+#{there}@beta /, out)
    end
  end

  # One state directory at two paths, as when a container mounts it twice: wf
  # notes a root under each, but the runs are the same. A symlink stands in
  # for the mount; its name sorts first, so order alone would pick it.
  def noted_twice
    two do |env, alpha, _beta, stores|
      mount = File.join(env["HOME"], "a-mount")
      File.symlink(env["XDG_STATE_HOME"], mount)
      Wf::Projects.new(env).note(Wf::Project.resolve(cwd: alpha, env: env.merge("XDG_STATE_HOME" => mount)))
      assert_equal 3, Dir.children(File.join(env["XDG_STATE_HOME"], "wf", "projects")).size
      yield env, alpha, stores, mount
    end
  end

  def test_a_root_noted_under_two_paths_lists_its_runs_once
    noted_twice do |env, alpha, stores|
      multi = Wf::Stores.for(Wf::Project.resolve(cwd: alpha, env: env), env: env, clock: Wf::FakeClock.new)
      assert_equal [stores["alpha"].runs.first, "#{stores["beta"].runs.first}@beta"], multi.runs
    end
  end

  def test_the_current_project_is_not_listed_again_under_its_other_path
    noted_twice do |env, alpha, stores, mount|
      project = Wf::Project.resolve(cwd: alpha, env: env.merge("XDG_STATE_HOME" => mount))
      multi = Wf::Stores.for(project, env: env, clock: Wf::FakeClock.new)
      assert_equal [stores["alpha"].runs.first, "#{stores["beta"].runs.first}@beta"], multi.runs
    end
  end

  # The path under this environment's state home is kept: the daemon's
  # held runs are matched by root path, and it is the one they carry.
  def test_the_machine_stores_keep_the_path_under_the_state_home
    noted_twice do |env, _alpha, stores|
      multi = Wf::Stores.machine(env: env, clock: Wf::FakeClock.new)
      assert_equal stores.values.map(&:root), multi.roots.map { |r| r.store.root }
    end
  end

  def test_the_multi_store_routes_reads_and_writes_to_the_runs_root
    two do |env, alpha, _beta, stores|
      multi = Wf::Stores.for(Wf::Project.resolve(cwd: alpha, env: env), env: env, clock: Wf::FakeClock.new)
      there = stores["beta"].runs.first
      q = "#{there}@beta"
      assert_includes multi.runs, q
      assert_includes multi.runs, stores["alpha"].runs.first
      assert_equal stores["beta"].events(there), multi.events(q)
      st, run = multi.route(q)
      assert_equal stores["beta"].root, st.root
      assert_equal there, run

      key = Wf::OwnerKey.load(Wf::OwnerKey.dir(env))
      result = Wf::Tui.submit(multi, Wf::Tui::App::Submit.new(run: q, exit: nil, text: "seen", kind: :dismiss), key)
      assert_kind_of Wf::Actions::Dismiss::Ok, result
      assert_equal "run.dismissed", stores["beta"].events(there).last["type"]
      assert_equal "seen", stores["beta"].blob(stores["beta"].events(there).last.dig("payload", "note_ref"))
      refute File.exist?(stores["alpha"].blob_path(stores["beta"].events(there).last.dig("payload", "note_ref")))
    end
  end

  def test_one_project_reads_as_before
    with_tmp do |tmp|
      env = { "XDG_STATE_HOME" => File.join(tmp, "state"), "HOME" => tmp, "PATH" => ENV.fetch("PATH") }
      Wf::Trust.from_env(env).trust!(Wf::Loader.digest(FAILS))
      Wf::OwnerKey.init!(Wf::OwnerKey.dir(env))
      alpha = project(tmp, "alpha")
      wf(alpha, env, "run", "fix", "one")
      here = Wf::Project.resolve(cwd: alpha, env: env)
      multi = Wf::Stores.for(here, env: env, clock: Wf::FakeClock.new)
      assert_equal here.state_root, multi.root
      assert_equal 1, multi.runs.size
      refute_includes multi.runs.first, "@"
    end
  end
end

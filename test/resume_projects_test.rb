# frozen_string_literal: true

require "test_helper"
require "support/acceptance"
require "wf/tui"

# Resuming another project's stale run, `wf resume <run>@<project>` and the
# TUI's y: the run carries on in its own root, from the directory it started
# in, whatever root or directory wf was started from.
class ResumeProjectsTest < Minitest::Test
  include WfTestHelpers

  # The script leaves where it ran, then fails: the run ends blocked.
  WHERE = <<~RUBY
    script :check, run: "pwd > where.txt; exit 1"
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

  def project(tmp, name, git: true)
    dir = File.join(tmp, name)
    FileUtils.mkdir_p(File.join(dir, "sub"))
    File.write(File.join(dir, "workflow.rb"), WHERE)
    return dir unless git

    git(dir, "init", "--quiet", "--initial-branch=main")
    git(dir, "add", "-A")
    git(dir, "commit", "--quiet", "-m", "init")
    dir
  end

  def adapter = @adapter ||= Wf::Adapters::Fake.new({}, clock: Wf::FakeClock.new, post: ->(*) { 0 })

  def cli(dir, env) = Wf::CLI.new(env: env, cwd: dir, out: StringIO.new, err: StringIO.new, clock: Wf::FakeClock.new,
                                  adapter: adapter)

  def wf(dir, env, *args)
    out = StringIO.new
    err = StringIO.new
    code = Wf::CLI.start(args, env: env, cwd: dir, out: out, err: err, clock: Wf::FakeClock.new, adapter: adapter)
    [code, out.string, err.string]
  end

  # The run's runner "died" in its step: the log ends at step.entered.
  def stale!(store, run)
    path = store.events_path(run)
    lines = File.readlines(path)
    File.write(path, lines.take(lines.index { |l| JSON.parse(l)["type"] == "step.entered" } + 1).join)
  end

  # lush (here) and grove (noted), grove's run started in grove/sub (grove
  # outside git) and stale.
  # Yields env, lush, grove, grove's store and its run.
  def two(grove_git: true, grove_root: nil, env_extra: {})
    with_tmp do |tmp|
      env = { "XDG_STATE_HOME" => File.join(tmp, "state"), "XDG_CONFIG_HOME" => File.join(tmp, "config"),
              "HOME" => tmp, "PATH" => ENV.fetch("PATH") }
      Wf::Trust.from_env(env).trust!(Wf::Loader.digest(WHERE))
      Wf::OwnerKey.init!(Wf::OwnerKey.dir(env))
      lush = project(tmp, "lush")
      grove = project(tmp, "grove", git: grove_git)
      FileUtils.mkdir_p(File.join(grove, grove_root)) if grove_root
      # Outside git, workflow.rb is found only in the run directory.
      sub = grove_git ? File.join(grove, "sub") : grove
      assert_equal 1, wf(sub, env, "run", "fix", "two")[0]
      root = Wf::Project.resolve(cwd: sub, env: env).state_root
      store = Wf::Store.new(root, clock: Wf::FakeClock.new)
      run = store.runs.first
      stale!(store, run)
      File.delete(File.join(sub, "where.txt"))
      yield env.merge(env_extra), lush, grove, store, run
    end
  end

  def test_run_started_records_the_directory_the_run_started_in
    two do |_env, _lush, grove, store, run|
      started = store.events(run).find { |e| e["type"] == "run.started" }
      assert_equal File.join(grove, "sub"), started.dig("payload", "dir")
    end
  end

  def test_wf_resume_carries_on_another_projects_run_in_its_root_and_directory
    two do |env, lush, grove, store, run|
      code, _out, err = wf(lush, env, "resume", "#{run}@grove")
      assert_equal 1, code, err # the step fails again: blocked
      assert_match(/run #{run} resumed/, err)
      assert_equal 1, store.events(run).count { |e| e["type"] == "run.started" && e.dig("payload", "cause") == "resume" }
      assert File.exist?(File.join(grove, "sub", "where.txt"))
      refute File.exist?(File.join(lush, "where.txt"))
    end
  end

  def test_the_tui_resumes_another_projects_run_with_its_root_and_directory
    two(env_extra: { "WF_STATE_DIR" => "/tui/own/root" }) do |env, lush, grove, store, run|
      # (a) the TUI's own WF_STATE_DIR names some other root.
      c = cli(lush, env)
      stores = Wf::Stores.for(Wf::Project.resolve(cwd: lush, env: env), env: env, clock: Wf::FakeClock.new)
      r = c.send(:tui_resume, stores, "#{run}@grove")
      assert_instance_of Wf::Tui::StartRun::ResumeOk, r, r.respond_to?(:message) && r.message
      l = adapter.launches.last
      assert_equal File.join(grove, "sub"), l[:cwd] # (d) where it started, not the checkout
      assert_equal store.root, l[:env]["WF_STATE_DIR"]
      assert_includes l[:command], "resume '#{run}'"
    end
  end

  # (b) grove's root is grove/sub/.wf: resolving from the checkout finds another.
  def test_the_tui_resume_names_a_root_the_checkout_would_not_find
    two(grove_root: "sub/.wf") do |env, lush, grove, store, run|
      assert_equal File.join(grove, "sub", ".wf"), store.root
      stores = Wf::Stores.for(Wf::Project.resolve(cwd: lush, env: env), env: env, clock: Wf::FakeClock.new)
      r = cli(lush, env).send(:tui_resume, stores, "#{run}@grove")
      assert_instance_of Wf::Tui::StartRun::ResumeOk, r, r.respond_to?(:message) && r.message
      assert_equal store.root, adapter.launches.last[:env]["WF_STATE_DIR"]
    end
  end

  # (c) grove is not a git repository: it has no checkout, but its run's directory.
  def test_the_tui_resumes_a_run_of_a_project_with_no_checkout
    two(grove_git: false) do |env, lush, grove, store, run|
      stores = Wf::Stores.for(Wf::Project.resolve(cwd: lush, env: env), env: env, clock: Wf::FakeClock.new)
      r = cli(lush, env).send(:tui_resume, stores, "#{run}@grove")
      assert_instance_of Wf::Tui::StartRun::ResumeOk, r, r.respond_to?(:message) && r.message
      assert_equal grove, adapter.launches.last[:cwd]
      assert_equal store.root, adapter.launches.last[:env]["WF_STATE_DIR"]
    end
  end

  # A run from before run.started recorded its directory, in a project with
  # no checkout: there is nowhere to resume it from, so the TUI says so.
  def test_the_tui_refuses_when_there_is_no_directory_to_resume_from
    two(grove_git: false) do |env, lush, _grove, store, run|
      path = store.events_path(run)
      lines = File.readlines(path).map do |l|
        e = JSON.parse(l)
        e["payload"].delete("dir") if e["type"] == "run.started"
        "#{JSON.generate(e)}\n"
      end
      File.write(path, lines.join)
      stores = Wf::Stores.for(Wf::Project.resolve(cwd: lush, env: env), env: env, clock: Wf::FakeClock.new)
      r = cli(lush, env).send(:tui_resume, stores, "#{run}@grove")
      assert_instance_of Wf::Tui::StartRun::Rejected, r
      assert_match(/does not record the directory/, r.message)
      assert_empty adapter.launches
    end
  end

  def test_an_old_run_of_a_git_project_resumes_from_its_checkout
    two do |env, lush, grove, store, run|
      path = store.events_path(run)
      lines = File.readlines(path).map do |l|
        e = JSON.parse(l)
        e["payload"].delete("dir") if e["type"] == "run.started"
        "#{JSON.generate(e)}\n"
      end
      File.write(path, lines.join)
      stores = Wf::Stores.for(Wf::Project.resolve(cwd: lush, env: env), env: env, clock: Wf::FakeClock.new)
      r = cli(lush, env).send(:tui_resume, stores, "#{run}@grove")
      assert_instance_of Wf::Tui::StartRun::ResumeOk, r, r.respond_to?(:message) && r.message
      assert_equal grove, adapter.launches.last[:cwd]
    end
  end
end

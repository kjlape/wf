# frozen_string_literal: true

require "test_helper"
require "support/acceptance"

# Decoupling 02: every command finds the project's workflow and state root.
class ProjectCLITest < Minitest::Test
  include WfTestHelpers

  FLOW = <<~RUBY
    script :hi, run: "echo hi"

    workflow :fix do
      step :say, by: :hi
    end
  RUBY

  def git(dir, *args)
    out, err, st = Open3.capture3(AcceptanceRun::GIT_ENV, "git", "-C", dir, *args)
    raise err unless st.success?

    out
  end

  # A client repository (origin acme/storefront) whose workflow lives in an
  # external workflows repository; yields the repo, the env and the flows dir.
  def client
    with_tmp do |tmp|
      dir = File.join(tmp, "storefront")
      FileUtils.mkdir_p(dir)
      git(dir, "init", "--quiet", "--initial-branch=main")
      File.write(File.join(dir, "README"), "hi\n")
      git(dir, "add", "-A")
      git(dir, "commit", "--quiet", "-m", "init")
      git(dir, "remote", "add", "origin", "git@github.com:acme/storefront.git")
      flows = File.join(tmp, "flows")
      FileUtils.mkdir_p(File.join(flows, "acme", "storefront"))
      File.write(File.join(flows, "acme", "storefront", "workflow.rb"), FLOW)
      FileUtils.mkdir_p(File.join(tmp, "config", "wf"))
      File.write(File.join(tmp, "config", "wf", "config.toml"), %(workflow_repos = ["#{flows}"]\n))
      env = { "XDG_STATE_HOME" => File.join(tmp, "state"), "XDG_CONFIG_HOME" => File.join(tmp, "config"),
              "HOME" => tmp, "PATH" => ENV.fetch("PATH") }
      Wf::Trust.from_env(env).trust!(Wf::Loader.digest(FLOW))
      yield dir, env, tmp
    end
  end

  def wf(dir, env, *args)
    out = StringIO.new
    err = StringIO.new
    code = Wf::CLI.start(args, env: env, cwd: dir, out: out, err: err, clock: Wf::FakeClock.new,
                               adapter: Wf::Adapters::Fake.new({}, clock: Wf::FakeClock.new, post: ->(*) { 0 }))
    [code, out.string, err.string]
  end

  def test_runs_an_external_workflow_with_state_outside_the_repository
    client do |dir, env, tmp|
      code, _out, err = wf(dir, env, "run", "fix", "say hi")
      assert_equal 0, code, err
      root = File.join(tmp, "state", "wf", "acme", "storefront")
      store = Wf::Store.new(root, clock: Wf::FakeClock.new)
      assert_equal 1, store.runs.size
      assert_equal "done", Wf::Signatures.project(store.events(store.runs.first)).state.to_s
      refute Dir.exist?(File.join(dir, ".wf"))
      assert_equal "", git(dir, "status", "--porcelain")

      code, out, = wf(dir, env, "status")
      assert_equal 0, code
      assert_includes out, "run:      #{store.runs.first} (workflow fix)"
    end
  end

  def test_the_project_is_noted_for_the_inbox
    client do |dir, env, tmp|
      wf(dir, env, "run", "fix", "say hi")
      noted = Wf::Projects.new(env).all
      assert_equal [["acme/storefront", File.join(tmp, "state", "wf", "acme", "storefront")]],
                   noted.map { |p| [p.name, p.root] }
    end
  end

  def test_no_workflow_is_refused_naming_both_places
    client do |dir, env, tmp|
      FileUtils.rm_rf(File.join(tmp, "flows"))
      code, _out, err = wf(dir, env, "run", "fix", "say hi")
      assert_equal 1, code
      assert_includes err, File.join(dir, "workflow.rb")
      assert_includes err, File.join(tmp, "flows", "acme", "storefront", "workflow.rb")
      assert_includes err, "wf skill"
    end
  end

  def test_answer_and_reply_read_the_projects_root
    client do |dir, env, tmp|
      assert_equal File.join(tmp, "state", "wf", "acme", "storefront"), Wf::Store.default_root(env, dir)
    end
  end
end

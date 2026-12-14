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
  def client(flow = FLOW, scripts: {})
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
      File.write(File.join(flows, "acme", "storefront", "workflow.rb"), flow)
      scripts.each do |path, body|
        file = File.join(flows, "acme", "storefront", path)
        FileUtils.mkdir_p(File.dirname(file))
        File.write(file, body)
        File.chmod(0o755, file)
      end
      FileUtils.mkdir_p(File.join(tmp, "config", "wf"))
      File.write(File.join(tmp, "config", "wf", "config.toml"), %(workflow_repos = ["#{flows}"]\n))
      env = { "XDG_STATE_HOME" => File.join(tmp, "state"), "XDG_CONFIG_HOME" => File.join(tmp, "config"),
              "HOME" => tmp, "PATH" => ENV.fetch("PATH") }
      Wf::Trust.from_env(env).trust!(Wf::Loader.digest(flow))
      yield dir, env, tmp
    end
  end

  # The per-project state root wf resolves for dir.
  def root(dir, env) = Wf::Project.resolve(cwd: dir, env: env).state_root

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
      store = Wf::Store.new(root(dir, env), clock: Wf::FakeClock.new)
      assert_equal 1, store.runs.size
      assert_equal "done", Wf::Signatures.project(store.events(store.runs.first)).state.to_s
      refute Dir.exist?(File.join(dir, ".wf"))
      assert_equal "", git(dir, "status", "--porcelain")

      code, out, = wf(dir, env, "status")
      assert_equal 0, code
      assert_includes out, "run:      #{store.runs.first} (workflow fix)"
    end
  end

  # Cycle daemon 06: wf run reads the stop request under XDG_STATE_HOME.
  def test_a_stop_request_refuses_a_new_run
    client do |dir, env, _tmp|
      Wf::Daemon::StopFlag.new(env).write!(why: "kernel update")
      code, _out, err = wf(dir, env, "run", "fix", "say hi")
      assert_equal 1, code
      assert_equal "wf: wf is stopping (kernel update); nothing new starts until wf daemon start\n", err
      runs = File.join(root(dir, env), "runs")
      assert_equal [], Dir.exist?(runs) ? Dir.children(runs) : [], "a refused run leaves no runs/<id>/"
    end
  end

  def test_the_project_is_noted_for_the_inbox
    client do |dir, env, tmp|
      wf(dir, env, "run", "fix", "say hi")
      noted = Wf::Projects.new(env).all
      assert_equal [["acme/storefront", root(dir, env)]],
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
      assert_includes err, "wf skill onboard"
    end
  end

  def results(dir, env)
    store = Wf::Store.new(root(dir, env), clock: Wf::FakeClock.new)
    run = store.runs.first
    events = store.events(run)
    reported = events.select { |e| e["type"] == "step.reported" }.to_h { |e| [e.dig("payload", "step"), e] }
    [events, reported.transform_values { |e| [e.dig("payload", "exit"), store.blob(e.dig("payload", "text_ref"))] }]
  end

  # 03: the workflow reads its project at the top level and in its block.
  def test_the_workflow_learns_its_project
    flow = <<~RUBY
      script :env, run: "env | grep '^WF_' | grep -v WF_STATE_DIR | sort"
      script :mine, run: File.join(project.dir, "bin/check")
      SAID = "\#{project.name} on \#{project.base} at \#{project.checkout}"

      workflow :fix do
        step :env, by: :env
        step :mine, by: :mine, input: { said: SAID, dir: project.dir }
      end
    RUBY
    client(flow, scripts: { "bin/check" => "#!/bin/sh\ncat\n" }) do |dir, env, tmp|
      code, _out, err = wf(dir, env, "run", "fix", "look")
      assert_equal 0, code, err
      _events, said = results(dir, env)
      flows = File.join(tmp, "flows", "acme", "storefront")
      assert_includes said["env"][1], "WF_PROJECT=acme/storefront\n"
      assert_includes said["env"][1], "WF_BASE_BRANCH=main\n"
      assert_includes said["env"][1], "WF_CHECKOUT=#{dir}\n"
      assert_includes said["env"][1], "WF_WORKFLOW_DIR=#{flows}\n"
      input = JSON.parse(said["mine"][1])
      assert_equal "acme/storefront on main at #{dir}", input.dig("input", "said")
      assert_equal flows, input.dig("input", "dir")
    end
  end

  # 03: a script named by an absolute path under the workflow's directory is
  # pinned at run start, like bin/test in the repository.
  def test_scripts_in_the_workflows_directory_are_pinned
    flow = <<~RUBY
      script :tamper, run: "echo changed >> \#{File.join(project.dir, "bin/check")}"
      script :check, run: File.join(project.dir, "bin/check")

      workflow :fix do
        step :tamper, by: :tamper
        step :check, by: :check, exits: [:done, :escalate]
      end
    RUBY
    client(flow, scripts: { "bin/check" => "#!/bin/sh\necho ok\n" }) do |dir, env, tmp|
      code, _out, err = wf(dir, env, "run", "fix", "look")
      assert_equal 0, code, err
      events, said = results(dir, env)
      pinned = events.find { |e| e["type"] == "script.pinned" && e.dig("payload", "script") == "check" }
      assert_equal File.join(tmp, "flows", "acme", "storefront", "bin/check"), pinned.dig("payload", "files", 0, "path")
      assert_equal "escalate", said["check"][0]
      assert_match(%r{wf: not run: .*bin/check \(pinned}, said["check"][1])
    end
  end

  # Agent env 02a: wf run passes the config's whitelist to its agents.
  def test_agents_get_the_configs_whitelisted_variables
    flow = %(agent :dev, launch: "claude"\n\nworkflow :fix do\n  step :build, by: :dev, prompt: "x"\nend\n)
    client(flow) do |dir, env, tmp|
      File.write(File.join(tmp, "config", "wf", "config.toml"),
                 %(workflow_repos = ["#{File.join(tmp, "flows")}"]\n[agents]\nenv = ["EXAMPLE_*"]\n))
      env = env.merge("EXAMPLE_TOKEN" => "t", "CLAUDE_CONFIG_DIR" => "/cfg", "OTHER" => "o")
      clock = Wf::FakeClock.new
      post = lambda do |e, exit_name, text|
        Wf::WritePath.new(env: e, clock: clock).call(["step.reported", "exit=#{exit_name}", text], out: StringIO.new, err: StringIO.new)
      end
      fake = Wf::Adapters::Fake.new({ "on_prompt" => [[{ "post" => { "exit" => "done", "text" => "ok" } }]] }, clock: clock, post: post)
      err = StringIO.new
      code = Wf::CLI.start(%w[run fix go], env: env, cwd: dir, out: StringIO.new, err: err, clock: clock, adapter: fake)
      assert_equal 0, code, err.string
      launched = fake.launches.first[:env]
      assert_equal %w[t /cfg], launched.values_at("EXAMPLE_TOKEN", "CLAUDE_CONFIG_DIR")
      refute launched.key?("OTHER")
    end
  end
end

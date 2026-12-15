# frozen_string_literal: true

require "test_helper"
require "support/acceptance"

# Decoupling 04: named run inputs, and a worktree base worked out per run.
class RunInputsTest < Minitest::Test
  include WfTestHelpers

  def git(dir, *args)
    out, err, st = Open3.capture3(AcceptanceRun::GIT_ENV, "git", "-C", dir, *args)
    raise err unless st.success?

    out
  end

  # A repo (no origin) with branch main and a feature branch one commit on.
  def project(flow)
    with_tmp do |tmp|
      dir = File.join(tmp, "alpha")
      FileUtils.mkdir_p(dir)
      git(dir, "init", "--quiet", "--initial-branch=main")
      File.write(File.join(dir, "README"), "hi\n")
      git(dir, "add", "-A")
      git(dir, "commit", "--quiet", "-m", "init")
      git(dir, "checkout", "--quiet", "-b", "feature")
      File.write(File.join(dir, "README"), "feature\n")
      git(dir, "commit", "--quiet", "-am", "feature")
      git(dir, "checkout", "--quiet", "main")
      File.write(File.join(dir, "workflow.rb"), flow)
      git(dir, "add", "workflow.rb")
      git(dir, "commit", "--quiet", "-m", "flow")
      env = { "XDG_STATE_HOME" => File.join(tmp, "state"), "XDG_CONFIG_HOME" => File.join(tmp, "config"),
              "HOME" => tmp, "PATH" => ENV.fetch("PATH") }
      Wf::Trust.from_env(env).trust!(Wf::Loader.digest(flow))
      yield dir, env, Wf::Store.new(Wf::Project.resolve(cwd: dir, env: env).state_root, clock: Wf::FakeClock.new)
    end
  end

  def wf(dir, env, *args)
    out = StringIO.new
    err = StringIO.new
    code = Wf::CLI.start(args, env: env, cwd: dir, out: out, err: err, clock: Wf::FakeClock.new,
                               adapter: Wf::Adapters::Fake.new({}, clock: Wf::FakeClock.new, post: ->(*) { 0 }))
    [code, out.string, err.string]
  end

  def reported(store, step)
    e = store.events(store.runs.first).find { |x| x["type"] == "step.reported" && x.dig("payload", "step") == step }
    store.blob(e.dig("payload", "text_ref"))
  end

  LISTED = <<~RUBY
    script :look, run: "cat"

    workflow :fix do
      step :look, by: :look
    end

    workflow :update, description: "Update a dependency from a PR", inputs: [:pr] do
      step :look, by: :look
    end
  RUBY

  def test_where_lists_the_workflows_with_descriptions_and_inputs
    project(LISTED) do |dir, env,|
      out = wf(dir, env, "where")[1]
      assert_match(/^workflows fix$/, out)
      assert_match(/^          update  \(Update a dependency from a PR; inputs: pr\)$/, out)
    end
  end

  def test_run_with_an_unknown_workflow_lists_the_workflows_before_the_refusal
    project(LISTED) do |dir, env,|
      code, _, err = wf(dir, env, "run", "nope", "x")
      assert_equal 1, code
      assert_includes err, "  fix\n  update  Update a dependency from a PR (inputs: pr)\n"
      # The refusal comes last: the daemon reports a child's last line.
      assert err.lines.last.start_with?("wf: no workflow :nope"), err
    end
  end

  def test_run_without_a_request_lists_the_workflows_before_the_usage
    project(LISTED) do |dir, env,|
      code, _, err = wf(dir, env, "run")
      assert_equal 64, code
      assert_includes err, "  update  Update a dependency from a PR (inputs: pr)\n"
      assert err.lines.last.start_with?("usage: wf run"), err
    end
  end

  FLOW = <<~RUBY
    script :look, run: "cat"

    workflow :fix do
      step :look, by: :look, input: { pr: inputs[:pr], all: inputs }
    end
  RUBY

  # The start form's leading lines take both spellings the command line does.
  def test_leading_lines_take_input_with_a_space_or_an_equals
    inputs, request = Wf::RunInputs.parse_text("--input pr=123\n--input=who=it's me\naddress the review\n")
    assert_equal({ "pr" => "123", "who" => "it's me" }, inputs)
    assert_equal "address the review\n", request
  end

  def test_inputs_are_recorded_and_the_workflow_and_scripts_read_them
    project(FLOW) do |dir, env, store|
      code, _out, err = wf(dir, env, "run", "fix", "--input", "pr=123", "--input=who=me", "address", "it")
      assert_equal 0, code, err
      started = store.events(store.runs.first).find { |e| e["type"] == "run.started" }
      assert_equal({ "pr" => "123", "who" => "me" }, started.dig("payload", "inputs"))
      assert_equal "address it", store.blob(started.dig("payload", "request_ref"))
      json = JSON.parse(reported(store, "look"))
      assert_equal "123", json.dig("input", "pr")
      assert_equal({ "pr" => "123", "who" => "me" }, json["inputs"])
      show = wf(dir, env, "show")[1]
      assert_includes show, "inputs:   pr=123 who=me\n"
    end
  end

  def test_a_run_without_inputs_records_none
    project(FLOW) do |dir, env, store|
      code, _out, err = wf(dir, env, "run", "fix", "just do it")
      assert_equal 0, code, err
      started = store.events(store.runs.first).find { |e| e["type"] == "run.started" }
      refute started["payload"].key?("inputs")
      refute JSON.parse(reported(store, "look")).key?("inputs")
    end
  end

  def test_a_bad_input_is_a_usage_error
    project(FLOW) do |dir, env, store|
      ["pr", "=1", "PR=1", "pr=1=2x"].first(3).each do |bad|
        code, _out, err = wf(dir, env, "run", "fix", "--input", bad, "req")
        assert_equal 64, code, bad
        assert_match(/--input name=value/, err)
      end
      code, _out, err = wf(dir, env, "run", "fix", "--input", "pr=1", "--input", "pr=2", "req")
      assert_equal 64, code
      assert_match(/pr is given twice/, err)
      assert_empty store.runs
    end
  end

  NEEDS = <<~RUBY
    script :look, run: "cat"

    workflow :update, inputs: [:pr, :why] do
      step :look, by: :look, input: inputs
    end
  RUBY

  def test_a_declared_input_left_out_refuses_the_run_before_it_starts
    project(NEEDS) do |dir, env, store|
      code, _out, err = wf(dir, env, "run", "update", "--input", "why=stale", "bring it up to date")
      assert_equal 64, code
      assert_match(/wf: workflow :update needs --input pr=<value>/, err)
      code, _out, err = wf(dir, env, "run", "update", "--input", "pr=", "--input", "why=x", "req")
      assert_equal 64, code
      assert_match(/needs --input pr=<value>/, err)
      code, _out, err = wf(dir, env, "run", "update", "req")
      assert_match(/needs --input pr=<value> --input why=<value>/, err)
      assert_empty store.runs
      code, _out, err = wf(dir, env, "run", "update", "--input", "pr=918", "--input", "why=x", "req")
      assert_equal 0, code, err
      assert_equal({ "pr" => "918", "why" => "x" }, JSON.parse(reported(store, "look"))["input"])
    end
  end

  def test_a_workflow_pinned_behind_migrations_still_runs_and_says_how_to_migrate
    project("wf_version \"0.2.0\"\n" + FLOW) do |dir, env, store|
      code, _out, err = wf(dir, env, "run", "fix", "go")
      assert_equal 0, code, err
      assert_includes err, "workflow.rb is pinned to wf 0.2.0; wf migrate prints the steps to #{Wf::VERSION}"
      assert_match(/^wf\s+0\.2\.0  \(pinned; wf migrate prints the steps to #{Regexp.escape(Wf::VERSION)}\)$/,
                   wf(dir, env, "where")[1])
      code, out, = wf(dir, env, "migrate")
      assert_equal 0, code
      assert_includes out, "from wf 0.2.0 to wf #{Wf::VERSION}"
      assert_includes wf(dir, env, "migrate", "0.2.0")[1], "to wf #{Wf::VERSION}"
    end
  end

  def test_a_current_pin_is_quiet_and_no_pin_is_said_by_where
    project("wf_version \"#{Wf::VERSION}\"\n" + FLOW) do |dir, env, _store|
      _code, _out, err = wf(dir, env, "run", "fix", "go")
      refute_includes err, "pinned"
      assert_match(/^wf\s+#{Regexp.escape(Wf::VERSION)}  \(pinned; up to date\)$/, wf(dir, env, "where")[1])
    end
    project(FLOW) do |dir, env, _store|
      assert_match(/^wf\s+not pinned  \(wf_version "#{Regexp.escape(Wf::VERSION)}" pins it\)$/, wf(dir, env, "where")[1])
      code, _out, err = wf(dir, env, "migrate")
      assert_equal 64, code
      assert_match(/no wf_version.*wf migrate <from>/, err)
    end
  end

  BASED = <<~RUBY
    worktree base: ->(run) { run.inputs.fetch(:branch) }
    script :where, run: "git log -1 --format=%s"

    workflow :fix do
      step :where, by: :where
    end
  RUBY

  def test_a_worktree_base_worked_out_from_the_inputs
    project(BASED) do |dir, env, store|
      code, _out, err = wf(dir, env, "run", "fix", "--input", "branch=feature", "on the feature")
      assert_equal 0, code, err
      created = store.events(store.runs.first).find { |e| e["type"] == "worktree.created" }
      assert_equal "feature", created.dig("payload", "base")
      assert_equal git(dir, "rev-parse", "feature").strip, created.dig("payload", "head")
      assert_equal "feature\n", reported(store, "where")
      assert_match(/worktree: .* from feature at #{created.dig("payload", "head")[0, 12]}/, wf(dir, env, "show")[1])
    end
  end

  def test_a_base_that_fails_refuses_the_run_with_no_event
    project(BASED) do |dir, env, store|
      code, _out, err = wf(dir, env, "run", "fix", "no branch given")
      assert_equal 1, code
      assert_match(/worktree base: KeyError: key not found: :branch/, err)
      assert_empty store.runs
    end
  end
end

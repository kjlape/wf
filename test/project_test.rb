# frozen_string_literal: true

require "test_helper"
require "support/acceptance"

# Decoupling 01: which project wf is run in, where its workflow and state
# live, and what its base branch is (Wf::Project, Wf::Config, wf where).
class ProjectTest < Minitest::Test
  include WfTestHelpers

  def git(dir, *args)
    out, err, st = Open3.capture3(AcceptanceRun::GIT_ENV, "git", "-C", dir, *args)
    raise err unless st.success?

    out
  end

  def repo(dir, branch: "master", origin: nil, origin_head: nil)
    FileUtils.mkdir_p(dir)
    git(dir, "init", "--quiet", "--initial-branch=#{branch}")
    File.write(File.join(dir, "README"), "hi\n")
    git(dir, "add", "-A")
    git(dir, "commit", "--quiet", "-m", "init")
    git(dir, "remote", "add", "origin", origin) if origin
    if origin_head
      git(dir, "update-ref", "refs/remotes/origin/#{origin_head}", "HEAD")
      git(dir, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/#{origin_head}")
    end
    dir
  end

  # A sandbox: state and config homes under tmp, never the user's.
  def env_for(tmp, extra = {})
    { "XDG_STATE_HOME" => File.join(tmp, "state"), "XDG_CONFIG_HOME" => File.join(tmp, "config"),
      "HOME" => tmp }.merge(extra)
  end

  def config(tmp, text)
    path = File.join(tmp, "config", "wf", "config.toml")
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, text)
  end

  def resolve(cwd, env) = Wf::Project.resolve(cwd: cwd, env: env)

  def test_named_from_origin_owner_and_name
    with_tmp do |tmp|
      {
        "git@github.com:acme/storefront.git" => "acme/storefront",
        "https://github.com/acme/storefront" => "acme/storefront",
        "https://github.com/acme/storefront.git/" => "acme/storefront",
        "ssh://git@gitlab.example.com:2222/acme/storefront.git" => "acme/storefront",
        "/srv/git/storefront.git" => "git/storefront"
      }.each_with_index do |(url, name), i|
        dir = repo(File.join(tmp, "r#{i}"), origin: url)
        p = resolve(dir, env_for(tmp))
        assert_equal name, p.name, url
        assert_equal "from origin, #{url}", p.name_source
      end
    end
  end

  def test_named_after_its_directory_without_a_remote
    with_tmp do |tmp|
      dir = repo(File.join(tmp, "alpha"))
      p = resolve(dir, env_for(tmp))
      assert_equal "alpha", p.name
      assert_equal "no remote: named after its directory", p.name_source
    end
  end

  def test_in_repo_workflow_from_the_run_directory_then_the_top_level
    with_tmp do |tmp|
      dir = repo(File.join(tmp, "alpha"))
      sub = File.join(dir, "app")
      FileUtils.mkdir_p(sub)
      File.write(File.join(dir, "workflow.rb"), HELLO)
      p = resolve(sub, env_for(tmp))
      assert_equal File.join(dir, "workflow.rb"), p.workflow_path
      assert_equal :repository, p.workflow_place
      assert_equal dir, p.workflow_dir

      File.write(File.join(sub, "workflow.rb"), HELLO)
      assert_equal File.join(sub, "workflow.rb"), resolve(sub, env_for(tmp)).workflow_path
    end
  end

  def test_external_workflow_by_owner_and_name
    with_tmp do |tmp|
      flows = File.join(tmp, "client-workflows")
      FileUtils.mkdir_p(File.join(flows, "acme", "storefront"))
      File.write(File.join(flows, "acme", "storefront", "workflow.rb"), HELLO)
      config(tmp, <<~TOML)
        # where client workflows live
        workflow_repos = ["~/nowhere", "#{flows}"]  # two of them
      TOML
      dir = repo(File.join(tmp, "storefront"), origin: "git@github.com:acme/storefront.git")
      p = resolve(dir, env_for(tmp))
      assert_equal File.join(flows, "acme", "storefront", "workflow.rb"), p.workflow_path
      assert_equal :external, p.workflow_place
      assert_equal File.join(flows, "acme", "storefront"), p.workflow_dir

      # The repository's own wins: the upgrade path for a client who adopts wf.
      File.write(File.join(dir, "workflow.rb"), HELLO)
      assert_equal :repository, resolve(dir, env_for(tmp)).workflow_place
    end
  end

  def test_external_workflow_by_directory_name_without_a_remote
    with_tmp do |tmp|
      flows = File.join(tmp, "flows")
      FileUtils.mkdir_p(File.join(flows, "alpha"))
      File.write(File.join(flows, "alpha", "workflow.rb"), HELLO)
      config(tmp, %(workflow_repos = ["#{flows}"]\n))
      p = resolve(repo(File.join(tmp, "alpha")), env_for(tmp))
      assert_equal File.join(flows, "alpha", "workflow.rb"), p.workflow_path
    end
  end

  def test_no_workflow_names_both_places_and_the_skill
    with_tmp do |tmp|
      flows = File.join(tmp, "flows")
      config(tmp, %(workflow_repos = ["#{flows}"]\n))
      dir = repo(File.join(tmp, "storefront"), origin: "git@github.com:acme/storefront.git")
      p = resolve(dir, env_for(tmp))
      assert_nil p.workflow_path
      err = assert_raises(Wf::Project::NoWorkflow) { p.workflow_path! }
      assert_includes err.message, File.join(dir, "workflow.rb")
      assert_includes err.message, File.join(flows, "acme", "storefront", "workflow.rb")
      assert_includes err.message, "wf skill onboard"
    end
  end

  def test_state_root_outside_the_repository_one_per_project
    with_tmp do |tmp|
      a = resolve(repo(File.join(tmp, "a"), origin: "git@github.com:acme/storefront.git"), env_for(tmp))
      b = resolve(repo(File.join(tmp, "alpha")), env_for(tmp))
      assert_equal File.join(tmp, "state", "wf", "acme", "storefront-#{tag(a.checkout)}"), a.state_root
      assert_equal File.join(tmp, "state", "wf", "alpha-#{tag(b.checkout)}"), b.state_root
      assert_equal "per project", a.state_source
      assert_equal "acme/storefront", a.name
      assert_equal "alpha", b.name
    end
  end

  # Eight hex of the sha256 of the main checkout's real path.
  def tag(checkout) = Digest::SHA256.hexdigest(File.realpath(checkout))[0, 8]

  def test_repositories_with_one_name_get_their_own_state_roots
    with_tmp do |tmp|
      a = resolve(repo(File.join(tmp, "a", "app")), env_for(tmp))
      b = resolve(repo(File.join(tmp, "b", "app")), env_for(tmp))
      assert_equal "app", a.name
      assert_equal "app", b.name
      refute_equal a.state_root, b.state_root
      origin = "git@github.com:acme/storefront.git"
      c = resolve(repo(File.join(tmp, "c", "storefront"), origin: origin), env_for(tmp))
      d = resolve(repo(File.join(tmp, "d", "storefront"), origin: origin), env_for(tmp))
      assert_equal c.name, d.name
      refute_equal c.state_root, d.state_root
    end
  end

  def test_an_existing_dot_wf_keeps_being_used
    with_tmp do |tmp|
      dir = repo(File.join(tmp, "wf"))
      FileUtils.mkdir_p(File.join(dir, ".wf"))
      sub = File.join(dir, "app")
      FileUtils.mkdir_p(sub)
      p = resolve(sub, env_for(tmp))
      assert_equal File.join(dir, ".wf"), p.state_root
      assert_equal "the repository's existing .wf/", p.state_source
    end
  end

  def test_wf_state_dir_overrides
    with_tmp do |tmp|
      dir = repo(File.join(tmp, "wf"))
      FileUtils.mkdir_p(File.join(dir, ".wf"))
      p = resolve(dir, env_for(tmp, "WF_STATE_DIR" => "elsewhere"))
      assert_equal File.join(dir, "elsewhere"), p.state_root
      assert_equal "WF_STATE_DIR", p.state_source
    end
  end

  def test_state_root_is_the_main_checkouts_from_a_linked_worktree
    with_tmp do |tmp|
      dir = repo(File.join(tmp, "alpha"))
      git(dir, "worktree", "add", "--quiet", "-b", "x", File.join(tmp, "wt"))
      p = resolve(File.join(tmp, "wt"), env_for(tmp))
      assert_equal "alpha", p.name
      assert_equal dir, p.checkout
      assert_equal File.join(tmp, "state", "wf", "alpha-#{tag(dir)}"), p.state_root
      assert_equal resolve(dir, env_for(tmp)).state_root, p.state_root
    end
  end

  def test_base_branch_is_origins_default_else_the_checked_out_branch
    with_tmp do |tmp|
      a = resolve(repo(File.join(tmp, "a"), branch: "trunk", origin: "git@x:acme/a.git", origin_head: "main"), env_for(tmp))
      assert_equal "main", a.base
      assert_equal "origin's default branch", a.base_source
      b = resolve(repo(File.join(tmp, "b"), branch: "trunk"), env_for(tmp))
      assert_equal "trunk", b.base
      assert_equal "the checked-out branch; no remote", b.base_source
      c = resolve(repo(File.join(tmp, "c"), branch: "trunk", origin: "git@x:acme/c.git"), env_for(tmp))
      assert_equal "trunk", c.base
      assert_equal "the checked-out branch; origin has no default branch here", c.base_source
    end
  end

  def test_outside_a_repository_it_is_the_directory_as_before
    with_tmp do |tmp|
      dir = File.join(tmp, "plain")
      FileUtils.mkdir_p(dir)
      p = resolve(dir, env_for(tmp))
      assert_equal File.join(dir, "workflow.rb"), p.candidates.first
      assert_equal File.join(dir, ".wf"), p.state_root
      assert_nil p.base
    end
  end

  def test_config_parser_refuses_what_it_does_not_read
    with_tmp do |tmp|
      config(tmp, %(workflow_repos = ["a"]\nfoo = { x = 1 }\n))
      err = assert_raises(Wf::Config::Error) { Wf::Config.load(env_for(tmp)) }
      assert_match(/config\.toml:2: /, err.message)
      config(tmp, %(workflow_repos = "a"\n))
      err = assert_raises(Wf::Config::Error) { Wf::Config.load(env_for(tmp)) }
      assert_match(/workflow_repos must be a list of strings/, err.message)
    end
    with_tmp { |tmp| assert_equal [], Wf::Config.load(env_for(tmp)).workflow_repos }
  end

  def test_a_malformed_config_is_one_line_and_exit_1_for_every_command
    with_tmp do |tmp|
      config(tmp, %(foo = { x = 1 }\n))
      dir = repo(File.join(tmp, "alpha"))
      Wf::OwnerKey.init!(Wf::OwnerKey.dir(env_for(tmp)))
      [%w[inbox], %w[tui], %w[show], %w[show 1], %w[events 1], %w[resume 1], %w[clean], %w[dismiss --run 1 x],
       %w[answer --run 1 done], %w[reply --run 1 hi], %w[status]].each do |args|
        out = StringIO.new
        err = StringIO.new
        code = Wf::CLI.new(env: env_for(tmp), cwd: dir, stdin: StringIO.new, out: out, err: err).call(args)
        assert_equal 1, code, args.join(" ")
        assert_match(/\Awf: .*config\.toml:1: [^\n]*\n\z/, err.string, args.join(" "))
      end
    end
  end

  def where(cwd, env)
    out = StringIO.new
    err = StringIO.new
    code = Wf::CLI.new(env: env, cwd: cwd, out: out, err: err).call(["where"])
    [code, out.string, err.string]
  end

  def test_wf_where_external_and_trusted
    with_tmp do |tmp|
      flows = File.join(tmp, "flows")
      FileUtils.mkdir_p(File.join(flows, "acme", "storefront"))
      File.write(File.join(flows, "acme", "storefront", "workflow.rb"), HELLO)
      config(tmp, %(workflow_repos = ["#{flows}"]\n))
      Wf::Trust.from_env(env_for(tmp)).trust!(Wf::Loader.digest(HELLO))
      dir = repo(File.join(tmp, "storefront"), branch: "x", origin: "git@github.com:acme/storefront.git",
                                               origin_head: "main")
      code, out, = where(dir, env_for(tmp))
      assert_equal 0, code
      assert_equal <<~TEXT, out
        project   acme/storefront  (from origin, git@github.com:acme/storefront.git)
        workflow  ~/flows/acme/storefront/workflow.rb  (external, trusted)
        wf        not pinned  (wf_version "#{Wf::VERSION}" pins it)
        workflows fix
        state     ~/state/wf/acme/storefront-#{tag(dir)}  (per project)
        base      main  (origin's default branch)
      TEXT
    end
  end

  def test_wf_where_in_repo_untrusted_and_missing
    with_tmp do |tmp|
      dir = repo(File.join(tmp, "alpha"))
      File.write(File.join(dir, "workflow.rb"), HELLO)
      code, out, = where(dir, env_for(tmp))
      assert_equal 0, code
      digest = Wf::Loader.digest(HELLO)
      assert_includes out, "project   alpha  (no remote: named after its directory)\n"
      assert_includes out, "workflow  ./workflow.rb  (in the repository, not trusted: wf trust #{digest})\n"
      assert_includes out, "base      master  (the checked-out branch; no remote)\n"

      File.delete(File.join(dir, "workflow.rb"))
      code, out, err = where(dir, env_for(tmp))
      assert_equal 1, code
      assert_includes out, "workflow  none\n"
      assert_includes err, "wf skill onboard"
    end
  end
end

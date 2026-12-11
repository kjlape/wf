# frozen_string_literal: true

require "test_helper"
require "socket"

class TrustTest < Minitest::Test
  include WfTestHelpers

  def test_untrusted_digest_is_refused_before_evaluation
    with_tmp do |dir|
      marker = File.join(dir, "evaluated")
      path = File.join(dir, "workflow.rb")
      File.write(path, %(File.write(#{marker.inspect}, "yes")\n#{HELLO}))
      trust = Wf::Trust.new(File.join(dir, "trust"))
      err = assert_raises(Wf::Loader::Untrusted) { Wf::Loader.load_file(path, trust: trust) }
      digest = Digest::SHA256.file(path).hexdigest
      assert_equal "wf: workflow.rb is not trusted (sha256 #{digest}). Review it, then run: wf trust #{digest}", err.message
      refute File.exist?(marker), "workflow.rb was evaluated before the trust check"

      trust.trust!(digest)
      Wf::Loader.load_file(path, trust: trust)
      assert File.exist?(marker)
    end
  end

  def test_trust_dir_is_user_level
    assert_equal "/x/state/wf/trust", Wf::Trust.from_env("XDG_STATE_HOME" => "/x/state").dir
    assert_equal File.join(Dir.home, ".local/state/wf/trust"), Wf::Trust.from_env({}).dir
  end

  def test_trust_rejects_non_digests
    with_tmp { |dir| assert_raises(ArgumentError) { Wf::Trust.new(dir).trust!("../../etc") } }
  end

  # --- what `wf trust` says of the runs it starts (trust and step hooks 09) ---

  DIGEST = Wf::Trust.digest(WfTestHelpers::HELLO)
  TRUSTED = "wf: trusted #{DIGEST}\n"

  # A short prefix: a unix socket path is limited to 107 bytes.
  def with_env
    Dir.mktmpdir("wft") do |dir|
      @tmp = File.realpath(dir)
      @env = { "XDG_STATE_HOME" => File.join(@tmp, "s"), "XDG_CONFIG_HOME" => File.join(@tmp, "c"), "HOME" => @tmp,
               "PATH" => ENV.fetch("PATH"), "SECRET" => "x" }
      yield
    end
  end

  def wf_trust(digest = DIGEST)
    out = StringIO.new
    err = StringIO.new
    code = Wf::CLI.start(["trust", digest], env: @env, cwd: @tmp, out: out, err: err, clock: Wf::FakeClock.new)
    assert_equal [0, ""], [code, err.string]
    out.string
  end

  def refused(*requests, project: "acme/storefront", source: HELLO)
    dir = File.join(@tmp, project.tr("/", "-"))
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "workflow.rb"), source)
    origin(dir, project)
    requests.each do |request|
      Wf::Waiting.new(@env, clock: Wf::FakeClock.new)
                 .keep(root: "/roots/#{project}", project: project, dir: dir, workflow: "fix", request: request, inputs: {},
                       bundle: Wf::Bundle.new("workflow.rb" => HELLO))
    end
  end

  # A daemon that answers a start of each request with what's given.
  def daemon(answers)
    paths = Wf::Daemon::Paths.new(@env)
    paths.prepare!
    File.open(paths.lock, File::RDWR | File::CREAT) do |lock|
      lock.flock(File::LOCK_EX)
      UNIXServer.open(paths.socket) do |server|
        asked = []
        thread = Thread.new do
          loop do
            conn = server.accept
            asked << JSON.parse(conn.gets)
            conn.puts JSON.generate(answers.fetch(asked.last["request"]))
            conn.close
          end
        end
        yield
        asked
      ensure
        thread.kill
      end
    end
  end

  def started(run) = { "ok" => true, "run" => run, "project" => "acme/storefront" }

  def test_wf_trust_with_nothing_waiting_says_what_it_always_did
    with_env do
      assert_equal TRUSTED, wf_trust
      assert_equal ["trust"], Dir.children(File.join(@tmp, "s", "wf"))
      refused("another's")
      assert_equal "wf: trusted #{"0" * 64}\n", wf_trust("0" * 64)
    end
  end

  def test_wf_trust_says_which_run_it_started
    with_env do
      refused("add a button")
      asked = daemon("add a button" => started("r-3f2a")) do
        assert_equal "#{TRUSTED}wf: r-3f2a started in the daemon (acme/storefront, fix)\n" \
                     "wf: follow it with: wf show r-3f2a@acme/storefront, or wf tui\n", wf_trust
      end
      # With the caller's environment, as wf run --background's.
      assert_equal [DIGEST, @env.slice(*Wf::Daemon::ENV_KEYS)], asked.fetch(0).values_at("digest", "env")
      refute asked[0]["env"].key?("SECRET")
      assert_equal TRUSTED, wf_trust
    end
  end

  def test_wf_trust_says_which_runs_it_started
    with_env do
      refused("one")
      refused("two", project: "example/app")
      daemon("one" => started("r-3f2a"), "two" => started("r-91be")) do
        assert_equal "#{TRUSTED}wf: r-3f2a started in the daemon (acme/storefront, fix)\n" \
                     "wf: r-91be started in the daemon (example/app, fix)\nwf: follow them with: wf tui\n", wf_trust
      end
    end
  end

  def test_wf_trust_says_why_a_run_did_not_start
    with_env do
      refused("rename the export menu", "add a button")
      daemon("rename the export menu" => { "ok" => false, "error" => "wf: no workflow :fix in workflow.rb" },
             "add a button" => started("r-3f2a")) do
        assert_equal "#{TRUSTED}wf: r-3f2a started in the daemon (acme/storefront, fix)\n" \
                     "wf: follow it with: wf show r-3f2a@acme/storefront, or wf tui\n" \
                     "wf: not started (acme/storefront, fix \"rename the export menu\"): no workflow :fix in workflow.rb\n",
                     wf_trust
      end
    end
  end

  def test_wf_trust_says_a_runs_workflow_has_changed
    with_env do
      refused("rename the export menu", source: "#{HELLO}# newer\n")
      assert_equal "#{TRUSTED}wf: not started (acme/storefront, fix \"rename the export menu\"): " \
                   "its workflow has changed since\n", wf_trust
    end
  end

  def test_wf_trust_without_a_daemon_says_how_many_wait_for_it
    with_env do
      refused("one", "two")
      assert_equal "#{TRUSTED}wf: 2 waiting runs start once the daemon runs (wf daemon start)\n", wf_trust
    end
  end

  # The trust itself worked.
  def test_wf_trust_exits_0_when_the_waiting_runs_cannot_be_read
    with_env do
      refused("one")
      FileUtils.mkdir_p(File.join(@tmp, "c", "wf"))
      File.write(Wf::Config.path(@env), "nonsense\n")
      out = StringIO.new
      err = StringIO.new
      assert_equal 0, Wf::CLI.start(["trust", DIGEST], env: @env, cwd: @tmp, out: out, err: err, clock: Wf::FakeClock.new)
      assert_equal TRUSTED, out.string
      assert_match(/config.toml/, err.string)
    end
  end
end

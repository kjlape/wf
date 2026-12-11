# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)
require "wf"
require "minitest/autorun"
require "tmpdir"
require "stringio"
require "yaml"

# Every ruby the tests spawn (bin/cycle, bin/precheck, exe/wf, script steps)
# would inherit bundle exec's env (RUBYOPT=-rbundler/setup, BUNDLE_GEMFILE,
# ...) and boot bundler, about 130ms a spawn. The gems are loaded by now;
# give subprocesses the env from before bundle exec, which drops only what
# bundler added.
ENV.replace(Bundler.original_env) if defined?(Bundler)

# Git in tests reads no global or system config: the developer's
# commit.gpgsign, hooks or templates cost time per commit, make the suite
# depend on gpg-agent, and can change results. Commits get a fixed identity.
ENV["GIT_CONFIG_GLOBAL"] = File::NULL
ENV["GIT_CONFIG_NOSYSTEM"] = "1"
ENV["GIT_AUTHOR_NAME"] = ENV["GIT_COMMITTER_NAME"] = "wf-test"
ENV["GIT_AUTHOR_EMAIL"] = ENV["GIT_COMMITTER_EMAIL"] = "wf-test@example.invalid"

# No test reaches the developer's tmux server: no TMUX or TMUX_PANE, a
# TMUX_TMPDIR of the run's own, and a `tmux` first on PATH that keeps every
# child there (test/support/no_tmux.rb).
require_relative "support/no_tmux"
WfTestNoTmux.suite!

# No test asks the machine's multiplexers: a daemon a test starts finds every
# kind not installed unless the test injects its own probe (mux_health:, or
# herdr_up: for herdr). (Daemons a test spawns get the same for herdr from
# HERDR_BIN_PATH: the wf-daemon-child fixture sets it, as does the env a
# test spawns exe/wf with.)
module WfTestNoMux
  NOT_INSTALLED = ->(_env) { "not installed" }

  def initialize(mux_health: {}, herdr_up: nil, **opts)
    health = Wf::Muxes::KINDS.keys.to_h { |kind| [kind, NOT_INSTALLED] }.merge(mux_health)
    super(mux_health: health, herdr_up: herdr_up, **opts)
  end
end
Wf::Daemon.prepend(WfTestNoMux)

require_relative "support/fast_polls"

# Where no herdr is, for the env of a wf a test spawns.
NO_HERDR = File.join(__dir__, "fixtures", "no-herdr")

module WfTestHelpers
  HELLO = <<~RUBY
    agent :dev, launch: "claude"

    workflow :fix do
      step :build, by: :dev, prompt: "Implement the request."
    end
  RUBY

  # A state directory the runner wrote before cycle multiplexers (tab_id, no
  # mux): r-old-done ended, r-old-stopped left in dev's turn, its tab
  # fake-tab-1. Copy it before writing to it (old_herdr_log).
  OLD_HERDR_LOG = File.join(__dir__, "fixtures", "old-herdr-log")

  # A writable copy of OLD_HERDR_LOG at dir/.wf; returns its root.
  def old_herdr_log(dir)
    FileUtils.cp_r(OLD_HERDR_LOG, File.join(dir, ".wf"))
    File.join(dir, ".wf")
  end

  # Makes a directory a checkout of that project, as its origin says: with no
  # `git init`, which takes time.
  def origin(dir, project)
    %w[objects refs].each { |part| FileUtils.mkdir_p(File.join(dir, ".git", part)) }
    File.write(File.join(dir, ".git", "HEAD"), "ref: refs/heads/main\n")
    File.write(File.join(dir, ".git", "config"), <<~GIT)
      [core]
        repositoryformatversion = 0
      [remote "origin"]
        url = https://git.invalid/#{project}.git
    GIT
  end

  # The views print paused times in local time; UTC keeps expectations fixed.
  def in_utc
    tz = ENV.fetch("TZ", nil)
    ENV["TZ"] = "UTC"
    yield
  ensure
    ENV["TZ"] = tz
  end

  def with_tmp
    Dir.mktmpdir("wf-test") { |dir| yield File.realpath(dir) }
  end

  def trusted_definition(dir, source = HELLO)
    trust = Wf::Trust.new(File.join(dir, "trust"))
    trust.trust!(Wf::Loader.digest(source))
    [Wf::Loader.load_source(source.b, trust: trust), trust]
  end
end

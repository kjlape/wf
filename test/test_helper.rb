# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)
require "wf"
require "minitest/autorun"
require "tmpdir"
require "stringio"
require "yaml"

# No test asks the machine's herdr: a daemon a test starts without its own
# herdr_up finds herdr not installed. (Daemons a test spawns get the same
# from HERDR_BIN_PATH: the wf-daemon-child fixture sets it, as does the env
# a test spawns exe/wf with.)
module WfTestNoHerdr
  NOT_INSTALLED = ->(_env) { raise Wf::Adapter::Missing, "herdr: not installed in tests" }

  def initialize(herdr_up: nil, **opts)
    super(herdr_up: herdr_up || NOT_INSTALLED, **opts)
  end
end
Wf::Daemon.prepend(WfTestNoHerdr)

# Where no herdr is, for the env of a wf a test spawns.
NO_HERDR = File.join(__dir__, "fixtures", "no-herdr")

module WfTestHelpers
  HELLO = <<~RUBY
    agent :dev, launch: "claude"

    workflow :fix do
      step :build, by: :dev, prompt: "Implement the request."
    end
  RUBY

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

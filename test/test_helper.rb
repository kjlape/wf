# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)
require "wf"
require "minitest/autorun"
require "tmpdir"
require "stringio"
require "yaml"

module WfTestHelpers
  HELLO = <<~RUBY
    agent :dev, launch: "claude"

    workflow :fix do
      step :build, by: :dev, prompt: "Implement the request."
    end
  RUBY

  def with_tmp
    Dir.mktmpdir("wf-test") { |dir| yield File.realpath(dir) }
  end

  def trusted_definition(dir, source = HELLO)
    trust = Wf::Trust.new(File.join(dir, "trust"))
    trust.trust!(Wf::Loader.digest(source))
    [Wf::Loader.load_source(source.b, trust: trust), trust]
  end
end

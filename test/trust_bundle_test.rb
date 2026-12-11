# frozen_string_literal: true

require "test_helper"
require "wf/tui/workflow_trust"

# Decoupling 05: a workflow's digest covers every Ruby file it loads with
# require_relative, and what runs is the bytes that were hashed.
class TrustBundleTest < Minitest::Test
  include WfTestHelpers

  MAIN = <<~RUBY
    require_relative "lib/ship"

    agent :dev, launch: Ship::LAUNCH

    workflow :fix do
      step :build, by: :dev, prompt: Ship.prompt("build")
      step :ship, by: :deliver
    end
  RUBY

  SHIP = <<~RUBY
    require_relative "words"

    module Ship
      LAUNCH = "claude"
      def self.prompt(what) = "\#{WORDS} \#{what}"
    end
    script :deliver, run: "bin/deliver"
  RUBY

  WORDS = %(WORDS = "please"\n)

  def layout(dir, main: MAIN, ship: SHIP, words: WORDS)
    FileUtils.mkdir_p(File.join(dir, "lib"))
    File.write(File.join(dir, "workflow.rb"), main)
    File.write(File.join(dir, "lib", "ship.rb"), ship)
    File.write(File.join(dir, "lib", "words.rb"), words)
    File.join(dir, "workflow.rb")
  end

  def trust_in(dir) = Wf::Trust.new(File.join(dir, "trust"))

  # A workflow.rb that is itself the bytes of some bundle would have that
  # bundle's digest, so trusting one would trust the other, whose code reads
  # differently: a helper's comment is live in it, as a string's #{}.
  def test_a_workflow_that_looks_like_a_bundle_is_refused
    with_tmp do |dir|
      words = %(WORDS = "please" # \#{exit!}\n)
      bundle = Wf::Bundle.read(layout(dir, words: words))
      twin = File.join(dir, "twin")
      FileUtils.mkdir_p(twin)
      File.binwrite(File.join(twin, "workflow.rb"), bundle.bytes)
      trust_in(dir).trust!(bundle.digest)
      err = assert_raises(Wf::DSL::Error) { Wf::Loader.load_file(File.join(twin, "workflow.rb"), trust: trust_in(dir)) }
      assert_equal "wf: workflow.rb starts as wf's own bundles do (# wf bundle 1); take that line out", err.message
      assert_equal bundle.sources, Wf::Bundle.parse(bundle.bytes).sources
    end
  end

  # Bundle reads helpers with prism, a default gem only from Ruby 3.3, and
  # bin/install's GEM_HOME holds only the gemspec's dependencies.
  def test_the_gemspec_needs_a_ruby_that_ships_prism
    spec = Gem::Specification.load(File.expand_path("../wf.gemspec", __dir__))
    refute spec.required_ruby_version.satisfied_by?(Gem::Version.new("3.2.9"))
    assert spec.required_ruby_version.satisfied_by?(Gem::Version.new("3.3.0"))
  end

  def test_a_single_file_keeps_its_digest
    with_tmp do |dir|
      path = File.join(dir, "workflow.rb")
      File.write(path, HELLO)
      bundle = Wf::Bundle.read(path)
      assert_equal Wf::Loader.digest(HELLO), bundle.digest
      assert_equal HELLO.b, bundle.bytes
      assert_equal ["workflow.rb"], bundle.files
    end
  end

  # The daemon asks a bound bundle whether its workflow has an agent
  # (cycle daemon 08 review), without evaluating it.
  def test_calls_finds_a_receiverless_call_in_any_file
    agentless = Wf::Bundle.new("workflow.rb" => "script :t, run: \"true\"\nx.agent(1)\n")
    refute agentless.calls?(:agent)
    helper = Wf::Bundle.new("workflow.rb" => %(require_relative "a"\n), "a.rb" => %([1].each { agent :dev, launch: "x" }\n))
    assert helper.calls?(:agent)
    assert Wf::Bundle.parse(helper.bytes).calls?(:agent)
  end

  def test_helpers_are_in_the_digest_and_a_change_untrusts_it
    with_tmp do |dir|
      path = layout(dir)
      bundle = Wf::Bundle.read(path)
      assert_equal ["workflow.rb", "lib/ship.rb", "lib/words.rb"], bundle.files
      refute_equal Wf::Loader.digest(MAIN), bundle.digest
      trust = trust_in(dir)
      trust.trust!(bundle.digest)
      d = Wf::Loader.load_file(path, trust: trust)
      assert_equal bundle.digest, d.digest
      assert_equal "claude", d.agent(:dev).launch
      assert_equal "bin/deliver", d.script(:deliver).run

      File.write(File.join(dir, "lib", "words.rb"), %(WORDS = "now"\n))
      err = assert_raises(Wf::Loader::Untrusted) { Wf::Loader.load_file(path, trust: trust) }
      assert_includes err.message, "covers workflow.rb, lib/ship.rb, lib/words.rb"
    end
  end

  def test_the_bound_bytes_load_without_the_files
    with_tmp do |dir|
      path = layout(dir)
      bundle = Wf::Bundle.read(path)
      trust = trust_in(dir)
      trust.trust!(bundle.digest)
      FileUtils.rm_rf(File.join(dir, "lib"))
      d = Wf::Loader.load_source(bundle.bytes, trust: trust)
      assert_equal "claude", d.agent(:dev).launch
      assert_equal bundle.bytes, d.source.b
      assert_equal bundle.digest, Wf::Loader.digest(d.source.b)
    end
  end

  def test_a_helper_runs_in_the_workflow_block_too
    with_tmp do |dir|
      path = layout(dir)
      trust = trust_in(dir)
      trust.trust!(Wf::Bundle.read(path).digest)
      d = Wf::Loader.load_file(path, trust: trust)
      prompts = []
      ctx = Object.new
      ctx.define_singleton_method(:step) { |_name, **o| prompts << o[:prompt] }
      ctx.instance_exec(&d.workflow(:fix).block)
      assert_equal ["please build", nil], prompts
    end
  end

  def test_require_relative_needs_a_string_literal
    with_tmp do |dir|
      path = layout(dir, main: %(name = "lib/ship"\nrequire_relative name\n#{HELLO}))
      err = assert_raises(Wf::DSL::Error) { Wf::Bundle.read(path) }
      assert_match(/workflow\.rb:2: require_relative needs a string literal/, err.message)
    end
  end

  # Bundle keys are relative to the workflow's directory, so an absolute
  # name would be trusted at scan time and missed at load time.
  def test_an_absolute_require_relative_is_refused
    with_tmp do |dir|
      helper = File.join(dir, "elsewhere", "x.rb")
      FileUtils.mkdir_p(File.dirname(helper))
      File.write(helper, "")
      path = layout(dir, main: %(\nrequire_relative #{helper.inspect}\n#{HELLO}))
      err = assert_raises(Wf::DSL::Error) { Wf::Bundle.read(path) }
      assert_match(/workflow\.rb:2: require_relative #{Regexp.escape(helper.inspect)}: /, err.message)
      assert_match(/relative path/, err.message)
    end
  end

  def test_a_missing_helper_names_it
    with_tmp do |dir|
      path = layout(dir, main: %(require_relative "nope"\n#{HELLO}))
      err = assert_raises(Wf::DSL::Error) { Wf::Bundle.read(path) }
      assert_match(%r{workflow\.rb:1: require_relative "nope": #{dir}/nope\.rb not found}, err.message)
    end
  end

  # An error raised from a helper names the helper's own file and line.
  def test_a_declaration_in_a_helper_names_the_helper
    with_tmp do |dir|
      path = layout(dir, words: %(WORDS = "please"\n\nagent :dev, launch: "codex"\n))
      trust = trust_in(dir)
      trust.trust!(Wf::Bundle.read(path).digest)
      err = assert_raises(Wf::DSL::Error) { Wf::Loader.load_file(path, trust: trust) }
      assert_match(%r{\Aworkflow\.rb:3: agent :dev: :dev is already declared \(agent, lib/words\.rb:3\)}, err.message)
    end
  end

  def test_a_step_a_helper_takes_names_the_helper
    with_tmp do |dir|
      ship = SHIP.sub("module Ship\n", "module Ship\n  def self.oops(ctx) = ctx.step(:x, by: :nobody, prompt: \"p\")\n")
      path = layout(dir, ship: ship, main: MAIN.sub("workflow :fix do\n", "workflow :fix do\n  Ship.oops(self)\n"))
      trust = trust_in(dir)
      trust.trust!(Wf::Bundle.read(path).digest)
      d = Wf::Loader.load_file(path, trust: trust)
      ctx = Wf::RunContext.new(Object.new, d)
      err = assert_raises(Wf::DSL::Error) { ctx.instance_exec(&d.workflow(:fix).block) }
      assert_match(%r{\Alib/ship\.rb:4: step :x: }, err.message)
    end
  end

  def test_require_relative_at_run_time_is_refused
    with_tmp do |dir|
      path = File.join(dir, "workflow.rb")
      File.write(path, %(agent :dev, launch: "claude"\nworkflow(:fix) { require_relative "x" }\n))
      File.write(File.join(dir, "x.rb"), "")
      trust = trust_in(dir)
      trust.trust!(Wf::Bundle.read(path).digest)
      d = Wf::Loader.load_file(path, trust: trust)
      ctx = Wf::RunContext.new(Object.new, d)
      err = assert_raises(Wf::DSL::Error) { ctx.instance_exec(&d.workflow(:fix).block) }
      assert_match(/require_relative belongs at the top of the file/, err.message)
    end
  end

  def test_the_trust_review_shows_every_file
    with_tmp do |dir|
      path = layout(dir)
      digest = Wf::Tui::WorkflowTrust.digest_of(path)
      assert_equal Wf::Bundle.read(path).digest, digest
      text, = Wf::Tui::WorkflowTrust.review(path, digest)
      assert_includes text, "covers workflow.rb, lib/ship.rb, lib/words.rb"
      assert_includes text, "== lib/words.rb"
      assert_includes text, WORDS
    end
  end
end

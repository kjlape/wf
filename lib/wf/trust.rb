# frozen_string_literal: true

require "digest"
require "fileutils"
require_relative "dsl"
require_relative "bundle"

module Wf
  # User-level trust records: one file per trusted workflow digest, under
  # $XDG_STATE_HOME/wf/trust/ (never in the repo).
  class Trust
    DIGEST = /\A[0-9a-f]{64}\z/

    def self.digest(bytes) = Digest::SHA256.hexdigest(bytes)

    def self.from_env(env)
      base = env["XDG_STATE_HOME"]
      base = File.join(Dir.home, ".local", "state") if base.nil? || base.empty?
      new(File.join(base, "wf", "trust"))
    end

    attr_reader :dir

    def initialize(dir)
      @dir = dir
    end

    def trusted?(digest) = digest.match?(DIGEST) && File.exist?(File.join(@dir, digest))

    # The digests trusted, or trusted again, since that time.
    def since(time)
      Dir.children(@dir).grep(DIGEST).select { |digest| File.mtime(File.join(@dir, digest)) >= time }
    rescue SystemCallError
      []
    end

    # Trusts a digest with a note: what `wf trust` and the TUI's t both call.
    def trust!(digest, note: nil)
      raise ArgumentError, "wf: #{digest.inspect} is not a sha256 digest" unless digest.match?(DIGEST)

      FileUtils.mkdir_p(@dir)
      File.write(File.join(@dir, digest), "#{note}\n")
    end
  end

  # Reads, trust-checks and evaluates workflow files.
  module Loader
    # bundle: the code that was refused.
    class Untrusted < StandardError
      attr_reader :bundle

      def initialize(message = nil, bundle: nil)
        super(message)
        @bundle = bundle
      end
    end

    # The file is trusted, but isn't the code that was approved.
    class Changed < StandardError; end

    def self.digest(bytes) = Trust.digest(bytes)

    # Nothing in the file is evaluated before the trust check passes.
    # The workflow file and every file it require_relative's are read (not
    # evaluated) first; the digest covers them all (Bundle).
    # expect: the only digest to load, when one was approved for this run.
    def self.load_file(path, trust:, display: File.basename(path), project: nil, expect: nil)
      raise DSL::Error, "wf: #{display} not found in #{File.dirname(File.expand_path(path))}" unless File.file?(path)

      load_bundle(Bundle.read(path, display: display), trust: trust, display: display, project: project, expect: expect)
    end

    # bytes: a bound blob, a single workflow.rb or a bundle.
    def self.load_source(bytes, trust:, display: "workflow.rb", project: nil)
      load_bundle(Bundle.parse(bytes, display: display), trust: trust, display: display, project: project)
    end

    def self.load_bundle(bundle, trust:, display:, project:, expect: nil)
      digest = bundle.digest
      unless trust.trusted?(digest)
        covers = "; covers #{bundle.files.join(", ")}" if bundle.files.size > 1
        raise Untrusted.new("wf: #{display} is not trusted (sha256 #{digest}#{covers}). Review it, then run: wf trust #{digest}",
                            bundle: bundle)
      end
      raise Changed, "wf: #{display} changed before this run started" if expect && expect != digest

      DSL.load(bundle.main, path: bundle.main_path, digest: digest, project: project, helpers: bundle.sources,
                            bound: bundle.bytes.dup.force_encoding(Encoding::UTF_8))
    end
  end
end

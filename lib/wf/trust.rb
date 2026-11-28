# frozen_string_literal: true

require "digest"
require "fileutils"
require_relative "dsl"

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

    # Trusts a digest with a note: what `wf trust` and the TUI's t both call.
    def trust!(digest, note: nil)
      raise ArgumentError, "wf: #{digest.inspect} is not a sha256 digest" unless digest.match?(DIGEST)

      FileUtils.mkdir_p(@dir)
      File.write(File.join(@dir, digest), "#{note}\n")
    end
  end

  # Reads, trust-checks and evaluates workflow files.
  module Loader
    class Untrusted < StandardError; end

    def self.digest(bytes) = Trust.digest(bytes)

    # Nothing in the file is evaluated before the trust check passes.
    def self.load_file(path, trust:, display: File.basename(path), project: nil)
      bytes = File.binread(path)
      load_source(bytes, trust: trust, display: display, project: project)
    rescue Errno::ENOENT
      raise DSL::Error, "wf: #{display} not found in #{File.dirname(File.expand_path(path))}"
    end

    def self.load_source(bytes, trust:, display: "workflow.rb", project: nil)
      digest = digest(bytes)
      unless trust.trusted?(digest)
        raise Untrusted, "wf: #{display} is not trusted (sha256 #{digest}). Review it, then run: wf trust #{digest}"
      end

      DSL.load(bytes.dup.force_encoding(Encoding::UTF_8), path: display, digest: digest, project: project)
    end
  end
end

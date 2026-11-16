# frozen_string_literal: true

require "digest"
require "fileutils"
require_relative "dsl"

module Wf
  # User-level trust records: one file per trusted workflow digest, under
  # $XDG_STATE_HOME/wf/trust/ (never in the repo).
  class Trust
    DIGEST = /\A[0-9a-f]{64}\z/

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

    def trust!(digest, note: nil)
      raise ArgumentError, "wf: #{digest.inspect} is not a sha256 digest" unless digest.match?(DIGEST)

      FileUtils.mkdir_p(@dir)
      File.write(File.join(@dir, digest), "#{note}\n")
    end
  end

  # Reads, trust-checks and evaluates workflow files.
  module Loader
    class Untrusted < StandardError; end

    def self.digest(bytes) = Digest::SHA256.hexdigest(bytes)

    # Nothing in the file is evaluated before the trust check passes.
    def self.load_file(path, trust:, display: File.basename(path))
      bytes = File.binread(path)
      load_source(bytes, trust: trust, display: display)
    rescue Errno::ENOENT
      raise DSL::Error, "wf: #{display} not found in #{File.dirname(File.expand_path(path))}"
    end

    def self.load_source(bytes, trust:, display: "workflow.rb")
      digest = digest(bytes)
      unless trust.trusted?(digest)
        raise Untrusted, "wf: #{display} is not trusted (sha256 #{digest}). Review it, then run: wf trust #{digest}"
      end

      DSL.load(bytes.dup.force_encoding(Encoding::UTF_8), path: display, digest: digest)
    end

    # The definition a run was bound to: its source is stored as the blob the
    # workflow.bound digest names, so later readers never re-read workflow.rb.
    def self.load_bound(store, events, trust:)
      bound = events.find { |e| e["type"] == "workflow.bound" && e["author"] == "runner" }
      raise Store::Error, "run has no workflow.bound event" unless bound

      load_source(store.blob(bound.dig("payload", "digest")).b, trust: trust)
    end
  end
end

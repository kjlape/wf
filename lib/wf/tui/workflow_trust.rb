# frozen_string_literal: true

require "open3"
require_relative "../trust"
require_relative "../bundle"
require_relative "../migrate"

module Wf
  module Tui
    # The TUI's view of workflow.rb's trust: I/O the loop does for the App.
    # Trusting goes through Trust#trust!, as `wf trust` does.
    module WorkflowTrust
      module_function

      # workflow.rb's digest when it is not trusted; nil when it is, or when
      # there is no workflow.rb.
      def untrusted(path, trust)
        digest = digest_of(path)
        digest unless digest.nil? || trust.trusted?(digest)
      end

      # workflow.rb's wf_version when wf migrate has steps past it (read
      # without running it, as wf where does); nil otherwise.
      def behind(path)
        pin = Migrate.pin(Bundle.read(path).main)
        pin if pin && Migrate.behind?(pin)
      rescue SystemCallError, DSL::Error
        nil
      end

      # The digest `wf run` checks: workflow.rb and every file it loads.
      def digest_of(path)
        Bundle.read(path).digest
      rescue SystemCallError, DSL::Error
        nil
      end

      # [text, note] for the trust pager: the digest in full, then the commit
      # that last changed workflow.rb, with its diff (and the uncommitted
      # diff, if any). note: that commit's short sha.
      # With helpers (Bundle), the digest covers each file: each gets its own
      # section, and one no commit has changed is shown in full.
      # waiting: how many runs trusting it starts, said first.
      def review(path, digest, waiting: 0)
        files = begin
          Bundle.read(path).files
        rescue SystemCallError, DSL::Error
          [File.basename(path)]
        end
        dir = File.dirname(path)
        helpers = files.size > 1
        text = +""
        text << "trusting this starts #{waiting} waiting run#{"s" unless waiting == 1}\n\n" if waiting.positive?
        text << "sha256 #{digest}\n\n"
        text << "covers #{files.join(", ")}\n\n" if helpers
        shas = files.map do |file|
          text << "== #{file}\n" if helpers
          section, sha = file_review(File.expand_path(file, dir), full: helpers)
          text << section
          text << "\n" if helpers
          sha
        end
        sha = shas.first
        [text, sha.to_s.empty? ? "trusted from wf tui (no commit)" : sha]
      end

      # [the last commit's diff and any uncommitted one, that commit's sha].
      def file_review(path, full:)
        dir = File.dirname(path)
        name = File.basename(path)
        sha = git(dir, "log", "-1", "--format=%h", "--", name)&.strip
        log = git(dir, "log", "-p", "-1", "--", name)
        dirty = git(dir, "diff", "HEAD", "--", name)
        text = +""
        if log.to_s.empty?
          text << "no commit has changed #{name}\n"
          text << File.read(path) if full && File.file?(path)
        else
          text << log
        end
        text << "\nuncommitted changes:\n#{dirty}" unless dirty.to_s.empty?
        [text, sha]
      end

      # :trusted, or :changed when workflow.rb is no longer that digest.
      def trust(path, digest, trust, note)
        return :changed unless digest_of(path) == digest

        trust.trust!(digest, note: note)
        :trusted
      end

      def git(dir, *args)
        out, _err, st = Open3.capture3("git", "-C", dir, *args)
        st.success? ? out : nil
      rescue SystemCallError
        nil
      end
    end
  end
end

# frozen_string_literal: true

require "open3"
require_relative "../trust"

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

      def digest_of(path)
        Trust.digest(File.binread(path))
      rescue SystemCallError
        nil
      end

      # [text, note] for the trust pager: the digest in full, then the commit
      # that last changed workflow.rb, with its diff (and the uncommitted
      # diff, if any). note: that commit's short sha.
      def review(path, digest)
        dir = File.dirname(path)
        name = File.basename(path)
        sha = git(dir, "log", "-1", "--format=%h", "--", name)&.strip
        log = git(dir, "log", "-p", "-1", "--", name)
        dirty = git(dir, "diff", "HEAD", "--", name)
        text = +"sha256 #{digest}\n\n"
        text << (log.to_s.empty? ? "no commit has changed #{name}\n" : log)
        text << "\nuncommitted changes:\n#{dirty}" unless dirty.to_s.empty?
        [text, sha.to_s.empty? ? "trusted from wf tui (no commit)" : sha]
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

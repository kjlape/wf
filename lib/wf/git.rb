# frozen_string_literal: true

require "open3"

module Wf
  # The git module: the only code that runs git. The runner calls it and
  # records what it resolved (worktree.created), so nothing downstream
  # re-runs git to learn where a run's worktree is or what it was based on.
  module Git
    class Error < StandardError; end

    module_function

    # The repository top level containing dir, or nil outside a repository.
    def toplevel(dir)
      out, _err, st = Open3.capture3("git", "-C", dir, "rev-parse", "--show-toplevel")
      st.success? ? File.realpath(out.strip) : nil
    rescue Errno::ENOENT
      raise Error, "wf: git is not installed"
    end

    # The commit sha a ref names.
    def resolve(repo, ref)
      git!(repo, "rev-parse", "--verify", "--quiet", "#{ref}^{commit}",
           fail: "wf: worktree base #{ref.inspect} does not name a commit in #{repo}").strip
    end

    # True when the tree at sha contains dir (a repo-relative directory).
    def tracked_dir?(repo, sha, dir)
      _out, _err, st = Open3.capture3("git", "-C", repo, "cat-file", "-e", "#{sha}:#{dir}")
      st.success?
    end

    # Creates a linked worktree at path on a new branch starting at sha.
    def add_worktree(repo, path:, branch:, sha:)
      git!(repo, "worktree", "add", "--quiet", "-b", branch, path, sha,
           fail: "wf: could not create worktree #{path} (branch #{branch})")
      File.realpath(path)
    end

    def git!(repo, *args, fail:)
      out, err, st = Open3.capture3("git", "-C", repo, *args)
      raise Error, [fail, err.strip].reject(&:empty?).join(": ") unless st.success?

      out
    rescue Errno::ENOENT
      raise Error, "wf: git is not installed"
    end
  end
end

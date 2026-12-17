# frozen_string_literal: true

require_relative "subprocess"

module Wf
  # The git module: the only code that runs git. The runner calls it and
  # records what it resolved (worktree.created), so nothing downstream
  # re-runs git to learn where a run's worktree is or what it was based on.
  module Git
    class Error < StandardError; end

    module_function

    # The repository top level containing dir, or nil outside a repository.
    def toplevel(dir)
      out, _err, st = Subprocess.capture3("git", "-C", dir, "rev-parse", "--show-toplevel")
      st.success? ? File.realpath(out.strip) : nil
    rescue Errno::ENOENT
      raise Error, "wf: git is not installed"
    end

    # The commit sha a ref names.
    def resolve(repo, ref)
      git!(repo, "rev-parse", "--verify", "--quiet", "#{ref}^{commit}",
           fail: "wf: worktree base #{ref.inspect} does not name a commit in #{repo}").strip
    end

    # The commit checked out in dir.
    def head(dir)
      git!(dir, "rev-parse", "--verify", "HEAD", fail: "wf: cannot read the commit in #{dir}").strip
    end

    # True when the tree at sha contains dir (a repo-relative directory).
    def tracked_dir?(repo, sha, dir)
      _out, _err, st = Subprocess.capture3("git", "-C", repo, "cat-file", "-e", "#{sha}:#{dir}")
      st.success?
    end

    # Creates a linked worktree at path on a new branch starting at sha.
    def add_worktree(repo, path:, branch:, sha:)
      git!(repo, "worktree", "add", "--quiet", "-b", branch, path, sha,
           fail: "wf: could not create worktree #{path} (branch #{branch})")
      File.realpath(path)
    end

    # The main worktree of the repository containing dir (the first entry of
    # `git worktree list`), so a base like HEAD means the owner's checkout
    # even when wf clean runs from inside a run's worktree. nil outside a repo.
    def main_worktree(dir)
      out, _err, st = Subprocess.capture3("git", "-C", dir, "worktree", "list", "--porcelain")
      return nil unless st.success?

      line = out.lines.find { |l| l.start_with?("worktree ") }
      line && File.realpath(line.delete_prefix("worktree ").chomp)
    rescue Errno::ENOENT
      raise Error, "wf: git is not installed"
    end

    # The branch checked out in dir, or nil when there's none (no repository,
    # or a detached HEAD).
    def branch(dir)
      out, _err, st = Subprocess.capture3("git", "-C", dir, "symbolic-ref", "--quiet", "--short", "HEAD")
      st.success? ? out.strip : nil
    rescue Errno::ENOENT
      nil
    end

    # The commit a local branch points at, or nil when it does not exist.
    def branch_head(repo, branch)
      out, _err, st = Subprocess.capture3("git", "-C", repo, "rev-parse", "--verify", "--quiet", "refs/heads/#{branch}")
      st.success? ? out.strip : nil
    end

    # True when the worktree at path has uncommitted or untracked changes.
    def dirty?(path)
      !git!(path, "status", "--porcelain", fail: "wf: cannot read the status of #{path}").strip.empty?
    end

    # How many commits are on ref but not on base.
    def ahead(repo, base, ref)
      git!(repo, "rev-list", "--count", "#{base}..#{ref}", fail: "wf: cannot compare #{ref} with #{base}").to_i
    end

    # A remote-tracking ref that has ref's head (preferring one of the same
    # name, so a pushed wf/<run> reads origin/wf/<run>), or nil. Read from
    # the local refs, without asking the remote.
    def on_remote(repo, ref)
      names = git!(repo, "for-each-ref", "--contains", ref, "--format=%(refname:lstrip=2)", "refs/remotes",
                   fail: "wf: cannot read the remote refs that have #{ref}").lines.map(&:strip)
      names.reject! { |n| n.end_with?("/HEAD") }
      names.find { |n| n.split("/", 2).last == ref } || names.first
    end

    def remove_worktree(repo, path, force: false)
      git!(repo, "worktree", "remove", *("--force" if force), path, fail: "wf: could not remove worktree #{path}")
    end

    def delete_branch(repo, branch, force: false)
      git!(repo, "branch", force ? "-D" : "-d", branch, fail: "wf: could not delete branch #{branch}")
    end

    # Deletes the branch only while it still points at sha: git refuses,
    # and Error is raised, when it has moved since sha was read.
    def delete_branch_at(repo, branch, sha)
      git!(repo, "update-ref", "-d", "refs/heads/#{branch}", sha,
           fail: "kept branch #{branch}: it moved after clean checked it")
    end

    def git!(repo, *args, fail:)
      out, err, st = Subprocess.capture3("git", "-C", repo, *args)
      raise Error, [fail, err.strip].reject(&:empty?).join(": ") unless st.success?

      out
    rescue Errno::ENOENT
      raise Error, "wf: git is not installed"
    end
  end
end

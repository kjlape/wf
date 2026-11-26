# frozen_string_literal: true

require "test_helper"
require "open3"

# bin/review-precheck: the review step's fallback: script in the dogfood
# workflow (cycle hardening-and-promotion 04). It decides only by the shape
# of base...commit: an empty diff goes back with changes, a diff of only
# Markdown that changes no Status: line is approved, and everything else goes
# to the reviewer.
class ReviewPrecheckTest < Minitest::Test
  include WfTestHelpers

  PRECHECK = File.expand_path("../bin/review-precheck", __dir__)
  GIT_ENV = {
    "GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_NOSYSTEM" => "1",
    "GIT_AUTHOR_NAME" => "wf", "GIT_AUTHOR_EMAIL" => "wf@example.invalid",
    "GIT_COMMITTER_NAME" => "wf", "GIT_COMMITTER_EMAIL" => "wf@example.invalid"
  }.freeze

  def git(dir, *args)
    out, err, st = Open3.capture3(GIT_ENV, "git", "-C", dir, *args)
    raise err unless st.success?

    out
  end

  def write(path, text)
    FileUtils.mkdir_p(File.dirname(File.join(@repo, path)))
    File.write(File.join(@repo, path), text)
  end

  def commit
    git(@repo, "add", "-A")
    git(@repo, "commit", "--quiet", "--allow-empty", "-m", "c")
    git(@repo, "rev-parse", "HEAD").strip
  end

  # Yields a block that commits files on a branch from base and runs the
  # pre-check on base...that commit.
  def repo
    with_tmp do |dir|
      @repo = dir
      git(dir, "init", "--quiet", "--initial-branch=master")
      write("README.md", "hi\n")
      write("cycles/x/01-a.md", "# A\n\nStatus: not started.\n\nBody.\n")
      write("lib/wf.rb", "x\n")
      base = commit
      yield(lambda do |files, input: {}|
        git(dir, "checkout", "--quiet", "--detach", base)
        files.each { |path, text| write(path, text) }
        head = commit
        stdin = JSON.generate({ "run" => "r-1", "step" => "review_1", "cwd" => dir, "worktree" => dir,
                                "commit" => head, "base" => base }.merge(input))
        out, err, st = Open3.capture3(GIT_ENV, PRECHECK, stdin_data: stdin, chdir: dir)
        [st.exitstatus, out, err]
      end)
    end
  end

  def verdict(out) = JSON.parse(out)

  def test_markdown_only_is_approved
    repo do |check|
      rc, out, = check.({ "README.md" => "hi\nmore\n", "docs/new.md" => "new\n" })
      assert_equal 0, rc
      assert_equal "approve", verdict(out)["exit"]
      assert_match(/only Markdown \(2 files: README\.md, docs\/new\.md\)/, verdict(out)["text"])
    end
  end

  def test_an_empty_diff_goes_back_with_changes
    repo do |check|
      rc, out, = check.({})
      assert_equal 0, rc
      assert_equal({ "exit" => "changes", "text" => "Nothing was committed: git diff base...commit is empty." },
                   verdict(out).tap { |v| v["text"] = v["text"].sub(/ \(\h+\.\.\.\h+\)/, "") })
    end
  end

  def test_a_status_line_goes_to_the_reviewer
    repo do |check|
      rc, out, = check.({ "cycles/x/01-a.md" => "# A\n\nStatus: done (r-1).\n\nBody.\n" })
      assert_equal 2, rc
      assert_match(%r{a Status: line changes \(cycles/x/01-a\.md\)}i, out)
    end
  end

  def test_anything_but_markdown_goes_to_the_reviewer
    repo do |check|
      { { "lib/wf.rb" => "y\n" } => %r{lib/wf\.rb},
        { "README.md" => "x\n", "mise.toml" => "[tools]\n" } => /mise\.toml/,
        { "bin/deliver" => "#!/bin/sh\n" } => %r{bin/deliver},
        { "workflow.rb" => "x\n" } => /workflow\.rb/ }.each do |files, named|
        rc, out, = check.(files)
        assert_equal 2, rc, files.keys.inspect
        assert_match(/not only Markdown/, out)
        assert_match named, out
      end
    end
  end

  def test_without_a_commit_it_does_not_decide
    repo do |check|
      rc, out, = check.({ "README.md" => "x\n" }, input: { "commit" => nil, "base" => nil })
      assert_equal 2, rc
      assert_match(/no commit and base/, out)
    end
  end
end

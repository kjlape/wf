# frozen_string_literal: true

require "test_helper"
require "open3"

# bin/cycle, the repo's DX helper for running a cycle's iterations. Every
# run here is a dry run against fixture cycles under a temp CYCLE_ROOT; mark
# commits in a fixture repository there.
class CycleBinTest < Minitest::Test
  include WfTestHelpers

  SCRIPT = File.expand_path("../bin/cycle", __dir__)

  def fixture
    with_tmp do |root|
      @root = root
      write("cycles/alpha/00-overview.md", "# alpha\n\nStatus: in progress.\n")
      write("cycles/alpha/01-first.md", "# 01\n\nStatus: done (r-1).\n")
      write("cycles/alpha/02-second.md", "# 02\n\nStatus: not started.\n")
      write("cycles/alpha/03-third.md", "# 03\n\nStatus: not started.\n")
      write("cycles/beta/00-overview.md", "# beta\n")
      write("cycles/notes/README.md", "not a cycle: no overview\n")
      yield
    end
  end

  def write(path, text)
    FileUtils.mkdir_p(File.dirname(File.join(@root, path)))
    File.write(File.join(@root, path), text)
  end

  def cycle(*args)
    out, err, st = Open3.capture3({ "CYCLE_ROOT" => @root }, SCRIPT, *args)
    [st.exitstatus, out, err]
  end

  def test_use_persists_the_cycle_and_show_marks_the_next_iteration
    fixture do
      rc, out, = cycle
      assert_equal 0, rc
      assert_includes out, "no current cycle"
      assert_equal [0, "current cycle: alpha\n", ""], cycle("use", "cycles/alpha/")
      assert_equal "alpha\n", File.read(File.join(@root, "tmp", "cycle"))
      _, out, = cycle
      assert_match(/^  01  01-first\s+done \(r-1\)$/, out)
      assert_match(/^> 02  02-second\s+not started$/, out)
      assert_match(/^\* alpha$/, cycle("list")[1])
      refute_includes cycle("list")[1], "notes"
    end
  end

  def test_run_builds_the_convention_request
    fixture do
      cycle("use", "alpha")
      request = '"Build cycles/alpha/03-third.md. Read cycles/alpha/00-overview.md first."'
      assert_equal [0, "exe/wf run fix #{request}\n", ""], cycle("run", "3", "-n")
      assert_equal [0, "exe/wf run gated #{request}\n", ""], cycle("run", "03", "--gated", "-n")
      assert_equal [0, "exe/wf run demo #{request}\n", ""], cycle("run", "3", "-w", "demo", "-n")
      assert_includes cycle("run", "next", "-n")[1], "02-second.md"
    end
  end

  def test_run_refuses_a_done_iteration_unless_forced
    fixture do
      cycle("use", "alpha")
      rc, _, err = cycle("run", "1", "-n")
      assert_equal 1, rc
      assert_includes err, "already done (r-1); pass --force"
      assert_includes cycle("run", "1", "-n", "--force")[1], "01-first.md"
    end
  end

  # pick is the cycle workflow's script step: wf's script contract (JSON on
  # stdin, the run's request is the cycle), and it ignores tmp/cycle.
  def pick(request)
    out, err, st = Open3.capture3({ "CYCLE_ROOT" => @root }, SCRIPT, "pick",
                                  stdin_data: JSON.generate({ "run" => "r-1", "request" => request }))
    [st.exitstatus, out, err]
  end

  def test_pick_prints_the_next_iterations_request
    fixture do
      request = "Build cycles/alpha/02-second.md. Read cycles/alpha/00-overview.md first.\n"
      assert_equal [0, request, ""], pick("alpha")
      assert_equal [0, request, ""], pick(" cycles/alpha/\n")
      refute File.exist?(File.join(@root, "tmp", "cycle"))
    end
  end

  def test_pick_says_complete_when_every_iteration_is_done
    fixture do
      write("cycles/alpha/02-second.md", "Status: done (r-2).\n")
      write("cycles/alpha/03-third.md", "Status: complete.\n")
      assert_equal [0, "complete: every iteration of alpha is done\n", ""], pick("alpha")
    end
  end

  # Exit 2: line 1 is the request (it goes to dev); then what the owner is
  # asked, reason first, then the slice's goal.
  def test_pick_escalates_an_iteration_that_waits_on_the_owner
    fixture do
      write("cycles/alpha/02-second.md", <<~MD)
        # 02: the second slice

        Status: not started. Needs the owner's decision A first.

        ## Goal

        Do the second thing,
        and do it well.

        ## Done when

        It is done.
      MD
      rc, out, = pick("alpha")
      assert_equal 2, rc
      assert_equal ["Build cycles/alpha/02-second.md. Read cycles/alpha/00-overview.md first.",
                    "Slice 02 the second slice waits on you: not started. Needs the owner's decision A first",
                    "",
                    "Do the second thing,",
                    "and do it well."],
                   out.lines.map(&:chomp)
    end
  end

  # A slice with '## The run' adds its first fenced block, for the owner.
  def test_pick_escalates_a_slice_with_a_run_and_shows_its_command
    fixture do
      write("cycles/alpha/02-second.md", <<~MD)
        # 02: a live run

        Status: not started. Run by hand by the owner.

        ## Goal

        See it work for real.

        ## The run

        Start it from the main checkout:

        ```sh
        exe/wf run fix "do the thing"
        ```

        ```sh
        exe/wf clean
        ```
      MD
      rc, out, = pick("alpha")
      assert_equal 2, rc
      assert_equal ["Build cycles/alpha/02-second.md. Read cycles/alpha/00-overview.md first.",
                    "Slice 02 a live run waits on you: not started. Run by hand by the owner",
                    "",
                    "See it work for real.",
                    "",
                    "To run it yourself:",
                    'exe/wf run fix "do the thing"'],
                   out.lines.map(&:chomp)
    end
  end

  # A git repo at the fixture root: commit the fixture on <branch>.
  def commit_fixture(branch)
    [%W[init -q -b #{branch}], %w[add -A], %w[commit -q -m fixture]].each { |args| git(*args) }
  end

  # The owner sets a by-hand slice's Status: on master; the run's worktree
  # still says not started. pick reads both and skips it.
  def test_pick_skips_a_slice_done_on_master_but_not_in_the_worktree
    fixture do
      write("cycles/alpha/02-second.md", "# 02\n\nStatus: done (by the owner).\n")
      commit_fixture("master")
      write("cycles/alpha/02-second.md", "# 02\n\nStatus: not started. Run by hand by the owner.\n")
      assert_equal [0, "Build cycles/alpha/03-third.md. Read cycles/alpha/00-overview.md first.\n", ""],
                   pick("alpha")
    end
  end

  def test_pick_skips_a_slice_done_in_the_worktree_only
    fixture do
      commit_fixture("master")
      write("cycles/alpha/02-second.md", "# 02\n\nStatus: done (r-2).\n")
      assert_equal [0, "Build cycles/alpha/03-third.md. Read cycles/alpha/00-overview.md first.\n", ""],
                   pick("alpha")
    end
  end

  # No master branch (or no repository at all, as in the other pick tests):
  # the worktree alone decides.
  def test_pick_uses_the_worktree_alone_without_a_master
    fixture do
      write("cycles/alpha/02-second.md", "# 02\n\nStatus: done (r-2).\n")
      commit_fixture("main")
      write("cycles/alpha/02-second.md", "# 02\n\nStatus: not started.\n")
      assert_equal [0, "Build cycles/alpha/02-second.md. Read cycles/alpha/00-overview.md first.\n", ""],
                   pick("alpha")
    end
  end

  def test_pick_fails_on_an_unknown_cycle_or_bad_input
    fixture do
      rc, _, err = pick("gamma")
      assert_equal 1, rc
      assert_includes err, 'no cycle "gamma"'
      out, err, st = Open3.capture3({ "CYCLE_ROOT" => @root }, SCRIPT, "pick", stdin_data: "not json")
      assert_equal [1, ""], [st.exitstatus, out]
      assert_includes err, "pick reads wf's script input"
    end
  end

  # Under the C locale Ruby reads files as US-ASCII; Status lines and goals
  # with emoji still show, pick and checkpoint, in the worktree and on master.
  def test_reads_non_ascii_slices_under_the_c_locale
    fixture do
      write("cycles/alpha/01-first.md", "# 01\n\nStatus: done (passed \u{1F44D} on GitHub).\n")
      write("cycles/alpha/02-second.md", "# 02: the second \u2014 slice\n\nStatus: not started \u{1F6A7}. " \
                                         "Run by hand by the owner.\n\n## Goal\n\nA \u{1F44D} goes out.\n")
      commit_fixture("master")
      c = { "CYCLE_ROOT" => @root, "LC_ALL" => "C", "LANG" => "C", "RUBYOPT" => nil }
      cycle("use", "alpha")
      out, err, st = Open3.capture3(c, SCRIPT)
      assert st.success?, err
      assert_includes out.force_encoding("UTF-8"), "done (passed \u{1F44D} on GitHub)"
      out, err, st = Open3.capture3(c, SCRIPT, "pick", stdin_data: JSON.generate({ "run" => "r-1", "request" => "alpha" }))
      assert_equal 2, st.exitstatus, err
      assert_includes out.force_encoding("UTF-8"), "Slice 02 the second \u2014 slice waits on you: not started \u{1F6A7}"
      assert_includes out, "A \u{1F44D} goes out."
    end
  end

  GIT_ENV = { "GIT_AUTHOR_NAME" => "t", "GIT_AUTHOR_EMAIL" => "t@t", "GIT_COMMITTER_NAME" => "t",
              "GIT_COMMITTER_EMAIL" => "t@t", "GIT_CONFIG_GLOBAL" => File::NULL, "GIT_CONFIG_NOSYSTEM" => "1" }.freeze

  # mark is the cycle workflow's script step after the owner says done at a
  # checkpoint: input.pick is pick's request line, input.note the owner's text.
  def mark(note, file: "02-second.md")
    input = { "run" => "r-1", "request" => "alpha",
              "input" => { "pick" => "Build cycles/alpha/#{file}. Read cycles/alpha/00-overview.md first.",
                           "note" => note } }
    out, err, st = Open3.capture3(GIT_ENV.merge("CYCLE_ROOT" => @root), SCRIPT, "mark", stdin_data: JSON.generate(input))
    [st.exitstatus, out, err]
  end

  def git(*args)
    out, err, st = Open3.capture3(GIT_ENV, "git", "-C", @root, *args)
    raise "git #{args.join(" ")}: #{err}" unless st.success?

    out
  end

  def by_hand_fixture
    fixture do
      write("cycles/alpha/02-second.md", "# 02\n\nStatus: not started. Run by hand by the owner.\n\n## Goal\n\nGo.\n")
      commit_fixture("master")
      git("checkout", "-q", "-b", "wf/r-1")
      yield
    end
  end

  def status_of(file = "02-second.md") = File.read(File.join(@root, "cycles/alpha", file))[/^Status:.*$/]

  def test_mark_sets_the_status_with_the_note_and_commits_on_the_branch
    by_hand_fixture do
      rc, out, = mark("ran it; looked fine")
      assert_equal 0, rc
      assert_equal "Status: done (ran it; looked fine).", status_of
      assert_equal "wf/r-1", git("symbolic-ref", "--short", "HEAD").strip
      assert_equal "cycles: alpha 02 done (marked at checkpoint)\n", git("log", "-1", "--format=%s")
      assert_equal "cycles/alpha/02-second.md\n", git("show", "--format=", "--name-only", "HEAD")
      assert_equal "", git("status", "--porcelain")
      assert_includes File.read(File.join(@root, "cycles/alpha/02-second.md")), "## Goal\n\nGo.\n"
      assert_includes out, "cycles: alpha 02 done (marked at checkpoint)"
    end
  end

  def test_mark_without_a_note_says_done
    by_hand_fixture do
      assert_equal 0, mark("  \n")[0]
      assert_equal "Status: done.", status_of
    end
  end

  def test_mark_joins_a_multi_line_note_with_spaces
    by_hand_fixture do
      assert_equal 0, mark("ran it\n  twice\n\nboth fine\n")[0]
      assert_equal "Status: done (ran it twice both fine).", status_of
    end
  end

  def test_mark_refuses_a_slice_without_a_status_line
    by_hand_fixture do
      write("cycles/alpha/02-second.md", "# 02\n\nNo status here.\n")
      git("commit", "-qam", "no status")
      rc, out, = mark("x")
      assert_equal 1, rc
      assert_includes out, "cycles/alpha/02-second.md has no Status: line"
      assert_equal "no status\n", git("log", "-1", "--format=%s")
    end
  end

  def test_mark_refuses_a_slice_already_done
    by_hand_fixture do
      rc, out, = mark("x", file: "01-first.md")
      assert_equal 1, rc
      assert_includes out, "cycles/alpha/01-first.md is already done (r-1)"
      assert_equal "Status: done (r-1).", status_of("01-first.md")
    end
  end

  def test_mark_refuses_a_slice_that_does_not_wait_on_the_owner
    by_hand_fixture do
      rc, out, = mark("x", file: "03-third.md")
      assert_equal 1, rc
      assert_includes out, "cycles/alpha/03-third.md does not wait on the owner (not started), so dev builds it"
      assert_equal "Status: not started.", status_of("03-third.md")
      assert_equal "fixture\n", git("log", "-1", "--format=%s")
    end
  end

  def test_mark_fails_with_gits_message_when_it_cannot_commit
    by_hand_fixture do
      git("checkout", "-q", "--detach")
      rc, out, = mark("x")
      assert_equal 1, rc
      assert_includes out, "not on a branch"
    end
  end

  def test_mark_fails_on_bad_input
    by_hand_fixture do
      out, _, st = Open3.capture3({ "CYCLE_ROOT" => @root }, SCRIPT, "mark", stdin_data: JSON.generate({ "input" => { "pick" => "complete: x" } }))
      assert_equal 1, st.exitstatus
      assert_includes out, "mark needs input.pick, pick's request line (Build cycles/<cycle>/<NN-name>.md. ...)"
    end
  end

  def test_run_all_starts_the_cycle_workflow
    fixture do
      cycle("use", "alpha")
      assert_equal [0, "exe/wf run cycle alpha\n", ""], cycle("run", "all", "-n")
    end
  end

  def test_errors_name_what_is_wrong
    fixture do
      assert_includes cycle("run", "1", "-n")[2], "no current cycle"
      assert_includes cycle("use", "gamma")[2], 'no cycle "gamma" (cycles: alpha, beta)'
      cycle("use", "alpha")
      assert_includes cycle("run", "9", "-n")[2], "has no iteration 9 (has: 1, 2, 3)"
      assert_includes cycle("run", "x", "-n")[2], "must be a number or 'next'"
      cycle("use", "beta")
      assert_includes cycle("run", "next", "-n")[2], "cycle beta has no iterations"
    end
  end
end

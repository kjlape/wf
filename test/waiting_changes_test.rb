# frozen_string_literal: true

require "test_helper"

# Trust and step hooks 12: what changed in a workflow since the version its
# project last ran that is still trusted (Waiting::Changes).
class WaitingChangesTest < Minitest::Test
  include WfTestHelpers

  def setup
    @tmp = File.realpath(Dir.mktmpdir("wf-test"))
    @clock = Wf::FakeClock.new(Time.utc(2026, 12, 1, 9, 0, 0))
    @store = Wf::Store.new(File.join(@tmp, "root"), clock: @clock)
    @trust = Wf::Trust.new(File.join(@tmp, "trust"))
  end

  def teardown = FileUtils.rm_rf(@tmp)

  def bundle(main = HELLO, **helpers) = Wf::Bundle.new("workflow.rb" => main, **helpers.transform_keys(&:to_s))

  # A run of the code, a minute after the last one.
  def ran(bundle, run, trusted: true)
    @clock.sleep(60)
    @store.append(run, type: "workflow.bound", author: "runner",
                       payload: { workflow: "fix", digest: @store.put_blob(bundle.bytes) })
    @trust.trust!(bundle.digest) if trusted
  end

  def changes(bundle) = Wf::Waiting::Changes.find(bundle, store: @store, trust: @trust)

  # The files that the changes' diffs make of base's, read strictly: every
  # line that goes or stays has to be base's own, at the place the diff says.
  def patched(base, diffs)
    diffs.each_with_object(base.transform_values(&:b)) do |diff, files|
      lines = diff.lines
      from, to = [lines.shift, lines.shift].zip(%w[--- +++]).map { |l, mark| l[/\A#{Regexp.escape(mark)} (.+)\n\z/, 1] or flunk(l) }
      old = from == "/dev/null" ? [] : files.delete(from).lines
      files[to] = apply(old, lines) unless to == "/dev/null"
      flunk("not all of it goes") if to == "/dev/null" && !apply(old, lines).empty?
    end
  end

  def apply(old, lines)
    out = []
    at = 0
    until lines.empty?
      m = /\A@@ -(\d+),(\d+) \+(\d+),(\d+) @@\n\z/.match(lines.shift) or flunk("not a hunk")
      start, gone, new_start, come = m.captures.map(&:to_i)
      first = gone.zero? ? start : start - 1
      assert_operator first, :>=, at
      out.concat(old[at...first])
      at = first
      assert_equal come.zero? ? new_start : new_start - 1, out.size
      until gone.zero? && come.zero?
        mark, text = lines[0][0], lines.shift[1..]
        if lines[0] == "\\ No newline at end of file\n"
          lines.shift
          text = text.delete_suffix("\n")
        end
        unless mark == "+"
          assert_equal old[at], text
          at += 1
          gone -= 1
        end
        unless mark == "-"
          out << text
          come -= 1
        end
        assert_includes " -+", mark
      end
    end
    out.concat(old[at..]).join
  end

  def test_the_code_of_the_latest_run_whose_code_is_still_trusted
    ran(bundle("one\n"), "r-c")
    ran(bundle("two\n"), "r-b")
    ran(bundle("three\n"), "r-a", trusted: false)
    File.utime(Time.local(2026, 12, 3, 23), Time.local(2026, 12, 3, 23), File.join(@trust.dir, bundle("two\n").digest))
    found = changes(bundle("new\n"))
    assert_equal ["2026-12-03", ["--- workflow.rb\n+++ workflow.rb\n@@ -1,1 +1,1 @@\n-two\n+new\n"]], [found.since, found.diffs]

    File.delete(File.join(@trust.dir, bundle("two\n").digest))
    assert_includes changes(bundle("new\n")).diffs.fetch(0), "\n-one\n"
    File.delete(File.join(@trust.dir, bundle("one\n").digest))
    assert_nil changes(bundle("new\n"))
  end

  # A state root may have runs of several projects (WF_STATE_DIR): one's code
  # isn't shown as what changed in another's.
  def test_only_a_run_of_the_projects_own_is_compared_with
    ran(bundle("ours\n"), "r-a")
    ran(bundle("theirs\n"), "r-b")
    asked = []
    find = ->(ours) { Wf::Waiting::Changes.find(bundle("new\n"), store: @store, trust: @trust, ours: ->(run) { asked << run; ours.(run) }) }
    assert_includes find.(->(run) { run == "r-a" }).diffs.fetch(0), "\n-ours\n"
    assert_equal %w[r-b r-a], asked
    assert_nil find.(->(_) { false })
    assert_nil find.(->(_) { raise "it can't be told" })
  end

  def test_nothing_to_compare_with
    assert_nil changes(bundle), "no run"
    ran(bundle("one\n"), "r-a")
    assert_nil changes(bundle("one\n")), "the very same code"
    refute_nil changes(bundle("two\n"))
    path = @store.blob_path(bundle("one\n").digest)
    File.binwrite(path, "two\n")
    assert_nil changes(bundle("two\n")), "a blob that is not what its name says"
    File.delete(path)
    assert_nil changes(bundle("two\n")), "a blob that is gone"
  end

  # One digest, trusted by hand, that stands for other files than a bundle
  # with them would have.
  def test_trusted_bytes_that_are_no_bundle_of_wfs_are_not_compared_with
    ["# wf bundle 1\n{}", "# wf bundle 1\nx", "# wf bundle 1\n{\"files\": [{\"path\":\"workflow.rb\",\"source\":\"x\"}]}",
     "# wf bundle 1\n[]"].each_with_index do |bytes, i|
      @clock.sleep(60)
      @store.append("r-#{i}", type: "workflow.bound", author: "runner", payload: { digest: @store.put_blob(bytes) })
      @trust.trust!(Wf::Trust.digest(bytes))
      assert_nil changes(bundle), bytes
    end
  end

  def test_a_log_that_cannot_be_read_is_no_run
    ran(bundle("one\n"), "r-a")
    ["", "{", "[]", "{}\n", "[]\n", "nonsense\n", "\xFF\n", %({"type":"workflow.bound"}\n),
     %({"type":"workflow.bound","ts":3,"payload":{"digest":4}}\n)].each_with_index do |text, i|
      path = @store.events_path("r-z#{i}")
      FileUtils.mkdir_p(File.dirname(path))
      File.binwrite(path, text)
    end
    assert_includes changes(bundle("new\n")).diffs.fetch(0), "\n-one\n"
  end

  # A workflow that another file became the first of runs other code, though
  # no file of it changed.
  def test_another_file_first_is_not_a_change_but_another_workflow
    ran(Wf::Bundle.new("a.rb" => "a\n", "b.rb" => "b\n"), "r-a")
    assert_nil changes(Wf::Bundle.new("b.rb" => "b\n", "a.rb" => "a\n"))
    assert_nil changes(Wf::Bundle.new("b.rb" => "c\n", "a.rb" => "a\n"))
  end

  def test_a_file_added_removed_renamed_or_swapped
    ran(bundle("m\n", "a.rb": "1\n", "b.rb": "2\n", "gone.rb": "3\n", "empty.rb": ""), "r-a")
    assert_equal ["--- workflow.rb\n+++ workflow.rb\n@@ -1,1 +1,1 @@\n-m\n+n\n",
                  "--- a.rb\n+++ a.rb\n@@ -1,1 +1,1 @@\n-1\n+2\n",
                  "--- b.rb\n+++ b.rb\n@@ -1,1 +1,1 @@\n-2\n+1\n",
                  "--- /dev/null\n+++ new.rb\n@@ -0,0 +1,1 @@\n+3\n",
                  "--- /dev/null\n+++ void.rb\n",
                  "--- gone.rb\n+++ /dev/null\n@@ -1,1 +0,0 @@\n-3\n",
                  "--- empty.rb\n+++ /dev/null\n"],
                 changes(bundle("n\n", "a.rb": "2\n", "b.rb": "1\n", "new.rb": "3\n", "void.rb": "")).diffs
  end

  def test_a_file_whose_name_spans_lines_is_one_line
    ran(bundle, "r-a")
    diff = changes(bundle(HELLO, "a\n+++ b.rb": "é\n")).diffs.fetch(0)
    assert_equal "--- /dev/null\n+++ a<U+000A>+++ b.rb\n@@ -0,0 +1,1 @@\n+é\n", diff.force_encoding("UTF-8")
  end

  def test_line_ends_blanks_and_a_last_line_without_one_are_changes
    { ["a\n", "a"] => "-a\n+a\n\\ No newline at end of file\n", ["a", "a\n"] => "-a\n\\ No newline at end of file\n+a\n",
      ["a\n", "a\r\n"] => "-a\n+a\r\n", ["a\n", "a \n"] => "-a\n+a \n", ["\ta\n", "  a\n"] => "-\ta\n+  a\n",
      ["a\n", "a\n\n"] => " a\n+\n", ["a", "b"] => "-a\n\\ No newline at end of file\n+b\n\\ No newline at end of file\n" }
      .each_with_index do |((old, new), lines), i|
      ran(bundle(old), "r-#{i}")
      assert_equal lines, changes(bundle(new)).diffs.fetch(0).lines.drop(3).join, [old, new].inspect
    end
  end

  def test_what_is_far_from_a_change_is_left_out
    old = (1..30).map { |i| "line #{i}\n" }
    ran(bundle(old.join), "r-a")
    new = old.dup
    new[4] = "five\n"
    new[10] = "eleven\n" # its three lines before meet those after five
    new[29] = "thirty\n"
    assert_equal ["@@ -2,13 +2,13 @@\n", "@@ -27,4 +27,4 @@\n"],
                 changes(bundle(new.join)).diffs.fetch(0).lines.grep(/\A@@/)
  end

  # What anybody trusting a diff relies on: it and the version it names make
  # the bytes that would run, whatever they are.
  def test_the_version_trusted_and_the_changes_make_the_bytes_that_would_run
    lines = ["x\n", "y\n", "\n", " x\n", "x \n", "-- x\n", "++ x\n", "@@ -1,1 +1,1 @@\n", "x\r\n", "\r", "\u{202E}\n", "é\n",
             "--- workflow.rb\n", "\\ No newline at end of file\n"]
    200.times do |i|
      names = %w[workflow.rb a.rb lib/b.rb ../c.rb].first(rand(1..4))
      pool = names.one? ? [*lines, "\xFF\n", "\xE2\x80", "\0\n"] : lines
      files = lambda do |from|
        names.select { |n| n == "workflow.rb" || rand < 0.8 }.to_h do |name|
          was = from.fetch(name, "").b.lines
          rand(0..4).times { rand < 0.4 ? was.delete_at(rand(was.size + 1)) : was.insert(rand(was.size + 1), pool.sample.b) }
          rand(0..12).times { was << pool.sample.b } if from.empty?
          was[-1] = was[-1].chomp if was.any? && rand < 0.2
          [name, was.join.force_encoding("UTF-8")]
        end
      end
      base = Wf::Bundle.new(files.({}))
      new = Wf::Bundle.new(files.(base.sources))
      next if new.digest == base.digest

      ran(base, "r-#{i}")
      made = patched(base.sources, changes(new).diffs)
      made = new.files.to_h { |f| [f, made.delete(f).force_encoding("UTF-8")] }.merge(made)
      assert_equal new.bytes, Wf::Bundle.new(made).bytes, [base.sources, new.sources].inspect
    end
  end

  # However much of it changed: past a point all of it goes and all comes.
  def test_a_long_file_rewritten_is_quick_and_still_the_whole_truth
    old = (1..3000).map { |i| "old #{i}\n" }.join
    new = (1..3000).map { |i| (i % 7).zero? ? "old #{i}\n" : "new #{i}\n" }.join
    ran(bundle(old), "r-a")
    from = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    diffs = changes(bundle(new)).diffs
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - from, :<, 2
    assert_equal new, patched({ "workflow.rb" => old }, diffs)["workflow.rb"]
  end

  # The same of what a page shows of a run wf refused, through the files.
  def test_what_a_page_shows_makes_the_files_that_would_run
    old = { "workflow.rb" => %(require_relative "lib/a"\nrequire_relative "lib/b"\n#{HELLO}), "lib/a.rb" => "A = 1\n", "lib/b.rb" => "B = 1" }
    new = { "workflow.rb" => %(require_relative "lib/a"\nrequire_relative "lib/c"\n#{HELLO}# more\n), "lib/a.rb" => "A = 1 \n",
            "lib/c.rb" => "B = 1\n" }
    waiting = Wf::Waiting.new({ "XDG_STATE_HOME" => File.join(@tmp, "state") }, clock: @clock)
    wanted = written(new)
    waiting.keep(root: @store.root, project: "acme/storefront", dir: @tmp, workflow: "fix", request: "x", inputs: {}, bundle: wanted)
    ran(written(old), "r-1")

    request = waiting.requests.fetch(0)
    code = waiting.bundle(request["digest"])
    page = Wf::Waiting::Page.new(request, request["runs"], code, changes(code))
    diffs = page.item[:body].filter_map { |block| block[:literal] }.drop(1)
    assert_equal 4, diffs.size
    assert_equal wanted.bytes, written(patched(old, diffs.map(&:b))).bytes
  end

  def written(files)
    dir = Dir.mktmpdir(nil, @tmp)
    files.each do |name, text|
      FileUtils.mkdir_p(File.dirname(File.join(dir, name)))
      File.binwrite(File.join(dir, name), text)
    end
    Wf::Bundle.read(File.join(dir, "workflow.rb"))
  end
end

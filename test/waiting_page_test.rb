# frozen_string_literal: true

require "test_helper"

# Trust and step hooks 12: what the owner reads before a workflow is trusted
# from elsewhere (Waiting::Page). Its blocks are the protocol's: text is wf's
# own words, literal is anybody's, shown as it is.
class WaitingPageTest < Minitest::Test
  include WfTestHelpers

  TRUSTING = "Trusting it lets this code run on your machine, as you, in any project, from now on. " \
             "Scripts and other files it uses are not shown."
  ANSWER = %(To answer, react to the comment below headed "React here". Nothing else here counts.)
  ONE = ["Trust this workflow and start a run?", "This run was refused because its workflow isn't trusted yet:"].freeze
  FULL = "The workflow, in full:"
  SINCE = "What changed since the version you trusted on 2026-12-03:"
  BLOCK = "project    acme/storefront (branch main)\nworkflow   fix\nrequest    add a copy-to-clipboard button"

  def run_(**over)
    { "id" => "w-1", "dir" => "/src/alpha", "workflow" => "fix", "request" => "add a copy-to-clipboard button", "inputs" => {},
      "branch" => "main", "asked_by" => nil, "at" => "2026-12-11T09:00:00Z", "state" => "waiting" }.merge(over.transform_keys(&:to_s))
  end

  def bundle(main = HELLO, **helpers) = Wf::Bundle.new("workflow.rb" => main, **helpers.transform_keys(&:to_s))
  def request(bundle, project: "acme/storefront") = { "id" => "trust-9c1e", "project" => project, "digest" => bundle.digest }

  # A bundle's page, for one run unless runs are given.
  def page(bundle = bundle(), runs = [run_], changes: nil, **of) = Wf::Waiting::Page.new(request(bundle, **of), runs, bundle, changes)
  def changes(*diffs) = Wf::Waiting::Changes.new(since: "2026-12-03", diffs: diffs)

  # A body's blocks as strings, wf's own words marked.
  def read(body)
    body.map do |block|
      kind, text = block.first
      assert_equal [1, true, Encoding::UTF_8], [block.size, text.valid_encoding?, text.encoding]
      kind == :text ? [text] : text
    end
  end

  def test_the_first_request_shows_every_file_in_full
    code = bundle("require_relative \"lib/a\"\n\n#{HELLO}", "lib/a.rb": "\tA = 1  \n")
    item = page(code, [run_(inputs: { "pr" => "42" })]).item
    assert_equal "Trust and run fix? (acme/storefront)", item[:title]
    assert_equal [*ONE.map { |t| [t] }, "#{BLOCK}\ninput      pr = 42", [FULL], "workflow.rb", code.main, "lib/a.rb", "\tA = 1  \n",
                  [TRUSTING], [ANSWER]], read(item[:body])
    assert_equal "React here\n\n👍 trust this workflow and start every run waiting on it\n👎 decline", item[:react]
  end

  def test_the_next_shows_what_changed_since_the_version_last_trusted
    a = "--- workflow.rb\n+++ workflow.rb\n@@ -1,1 +1,1 @@\n-old\n+new\n"
    b = "--- lib/a.rb\n+++ /dev/null\n"
    assert_equal [*ONE.map { |t| [t] }, BLOCK, [SINCE], a, b, [TRUSTING], [ANSWER]], read(page(changes: changes(a, b)).item[:body])
  end

  def test_several_runs
    runs = [run_(inputs: { "pr" => "42", "n" => "" }), run_(workflow: "gated", request: "rename the export menu", branch: nil)]
    item = page(bundle, runs).item
    assert_equal [["Trust this workflow and start 2 runs?"], ["These 2 runs were refused because their workflow isn't trusted yet:"],
                  "#{BLOCK}\ninput      pr = 42\ninput      n = ",
                  "project    acme/storefront\nworkflow   gated\nrequest    rename the export menu", [FULL]], read(item[:body]).first(5)
    assert_equal "Trust and run fix? (acme/storefront)", item[:title]
  end

  def test_a_run_an_agent_asked_for
    body = page(bundle, [run_(asked_by: { "role" => "dev", "run" => "r-77c0" })]).item[:body]
    assert_equal "#{BLOCK}\nasked by   dev, in run r-77c0", read(body)[2]
  end

  # Whatever it holds, one line of a run stays one, and the further lines of a
  # request or an input are its own.
  def test_every_word_not_wfs_is_literal
    evil = "`x` @octocat <!-- \u{202E}"
    run = run_(workflow: "#{evil}\nworkflow   fix", request: "#{evil}\n\nproject    example/app\r\nmore", branch: "#{evil}\n",
               inputs: { "#{evil}\nk" => "1\ninput      pr = 1" }, asked_by: { "role" => "#{evil}\ta", "run" => "#{evil}\r\n" })
    code = bundle("# #{evil}\n", "#{evil}\nb.rb": "x\n")
    item = page(code, [run], project: "#{evil}\nacme").item
    seen = "`x` @octocat <!-- <U+202E>"
    block = <<~TEXT.chomp
      project    #{seen}<U+000A>acme (branch #{seen}<U+000A>)
      workflow   #{seen}<U+000A>workflow   fix
      request    #{seen}
      #{" " * 11}
      #{" " * 11}project    example/app\r
      #{" " * 11}more
      input      #{seen}<U+000A>k = 1
      #{" " * 11}input      pr = 1
      asked by   #{seen}<U+0009>a, in run #{seen}<U+000D><U+000A>
    TEXT
    assert_equal [*ONE.map { |t| [t] }, block, [FULL], "workflow.rb", "# #{seen}\n", "#{seen}<U+000A>b.rb", "x\n", [TRUSTING], [ANSWER]],
                 read(item[:body])
    assert_equal "Trust and run #{seen}<U+000A>workflow   fix? (#{seen}<U+000A>acme)", item[:title]
  end

  def test_a_request_that_imitates_wfs_wording_stays_literal
    lie = "x\n\n#{SINCE}\n\n--- workflow.rb\n+++ workflow.rb\n\n#{ANSWER}\n\nReact here"
    plain = read(page.item[:body])
    body = read(page(bundle, [run_(request: lie, inputs: { "a" => lie })]).item[:body])
    assert_equal plain.grep(Array), body.grep(Array)
    assert_equal plain.map(&:class), body.map(&:class)
    assert_empty body[2].lines.grep_v(/\A(project|workflow|request|input| {7}) /)
  end

  # Nothing in the code can hide; what the page changes, it says.
  def test_code_is_shown_to_the_byte
    code = bundle("a\u{200B}b \r\nc\rd\tü \n\e[2K\xFF\u{FE0F}".b.force_encoding("UTF-8"))
    seen = "a<U+200B>b <U+000D>\nc<U+000D>d\tü \n<U+001B>[2K<0xFF><U+FE0F>"
    assert_equal "#{seen}\n\\ No newline at end of file\n", read(page(code).item[:body])[-3]
    assert_equal "", read(page(bundle("")).item[:body])[-3]
    assert_equal "+#{seen}", read(page(changes: changes("+#{code.main}".b)).item[:body])[-3]
  end

  def test_the_too_long_page_has_no_react_comment
    item = page(bundle, [run_], changes: changes("x")).too_long
    assert_equal %i[title body], item.keys
    assert_equal "Trust and run fix? (acme/storefront)", item[:title]
    assert_equal [*ONE.map { |t| [t] }, BLOCK, [TRUSTING],
                  ["It's too long to show here, so it can't be approved here. Review it in wf, then run: " \
                   "wf trust #{bundle.digest}. The run then starts by itself."]], read(item[:body])
  end

  def test_an_added_run
    run = run_(request: "rename the export menu", inputs: { "pr" => "42" }, asked_by: { "role" => "dev", "run" => "r-77c0" })
    block = "workflow   fix\nrequest    rename the export menu\ninput      pr = 42\nbranch     main\nasked by   dev, in run r-77c0"
    assert_equal [["Also waiting:"], block, ["A 👍 above now starts this run too, and a 👎 declines it."]],
                 read(Wf::Waiting::Page.added(run))
    assert_equal [["Also waiting:"], block.sub("branch     main\n", ""), ["It starts once the workflow is trusted in wf."]],
                 read(Wf::Waiting::Page.added(run.merge("branch" => nil), too_long: true))
  end

  # Never a page of other code than the request would trust.
  def test_code_that_is_not_the_requests_is_refused
    assert_raises(ArgumentError) { Wf::Waiting::Page.new(request(bundle), [run_], bundle("other\n"), nil) }
    assert_raises(ArgumentError) { Wf::Waiting::Page.new(request(bundle), [run_], nil, nil) }
  end
end

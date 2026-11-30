# frozen_string_literal: true

require "test_helper"

# `wf migrate <from> <to>`: the steps for moving a project's workflow from one
# wf version to a later one, printed as one skill an agent can follow.
class MigrateTest < Minitest::Test
  include WfTestHelpers

  def steps(dir, files)
    FileUtils.cp(File.join(Wf::Migrate::DIR, "SKILL.md"), dir)
    files.each { |name, body| File.write(File.join(dir, name), body) }
    dir
  end

  def skill(from, to, dir:, current: "0.5.0") = Wf::Migrate.skill(from, to, dir: dir, current: current)

  def test_the_steps_after_from_up_to_and_including_to_in_version_order
    with_tmp do |dir|
      steps(dir, "0.10.0.md" => "ten\n", "0.2.0.md" => "two\n", "0.3.0.md" => "three\n", "0.4.0.md" => "four\n",
                 "README" => "not a step\n")
      text = skill("0.2.0", "0.10.0", dir: dir, current: "0.10.0")
      assert text.start_with?("---\nname: wf-migrate\ndescription: "), text[0, 60]
      assert_includes text, "from wf 0.2.0 to wf 0.10.0"
      refute_includes text, "{{"
      refute_includes text, "two"
      refute_includes text, "not a step"
      at = ["## wf 0.3.0\n\nthree", "## wf 0.4.0\n\nfour", "## wf 0.10.0\n\nten"].map { |s| text.index(s) }
      assert at.all?, text
      assert_equal at.sort, at
    end
  end

  def test_no_steps_between_says_there_is_nothing_to_change
    with_tmp do |dir|
      steps(dir, "0.4.0.md" => "four\n")
      [%w[0.2.0 0.3.0], %w[0.4.0 0.4.0]].each do |from, to|
        text = skill(from, to, dir: dir)
        assert_includes text, "Nothing to change"
        refute_includes text, "four"
      end
    end
  end

  def test_backwards_bad_versions_and_versions_past_this_wf_are_refused
    with_tmp do |dir|
      err = assert_raises(Wf::Migrate::Error) { skill("0.3.0", "0.2.0", dir: dir) }
      assert_match(/forward only/, err.message)
      err = assert_raises(Wf::Migrate::Error) { skill("latest", "0.2.0", dir: dir) }
      assert_match(/"latest" is not a version/, err.message)
      err = assert_raises(Wf::Migrate::Error) { skill("0.2.0", "0.6.0", dir: dir) }
      assert_match(/wf 0\.5\.0 knows migrations up to 0\.5\.0.*0\.6\.0/, err.message)
    end
  end

  # The CLI, with the steps wf ships.

  def wf(*args)
    out = StringIO.new
    err = StringIO.new
    code = Wf::CLI.new(env: {}, out: out, err: err).call(["migrate", *args])
    [code, out.string, err.string]
  end

  def test_wf_migrate_prints_the_skill_for_the_shipped_steps
    code, out, err = wf("0.2.0", Wf::VERSION)
    assert_equal 0, code, err
    assert out.start_with?("---\nname: wf-migrate\n")
    assert_includes out, "## wf 0.3.0"
    assert_includes out, "inputs: [:pr]"
  end

  def test_wf_migrate_usage_and_refusals
    code, _out, err = wf("0.2.0", "0.3.0", "0.4.0")
    assert_equal 64, code
    assert_match(/usage: wf migrate \[<from> \[<to>\]\]/, err)
    code, _out, err = wf(Wf::VERSION, "0.2.0")
    assert_equal 64, code
    assert_match(/forward only/, err)
  end

  def test_every_shipped_step_is_named_for_a_version_no_later_than_this_one
    Dir[File.join(Wf::Migrate::DIR, "*.md")].reject { |f| File.basename(f) == "SKILL.md" }.each do |f|
      v = File.basename(f, ".md")
      assert Gem::Version.correct?(v), f
      assert_operator Gem::Version.new(v), :<=, Gem::Version.new(Wf::VERSION), f
    end
  end
end

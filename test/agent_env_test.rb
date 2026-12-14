# frozen_string_literal: true

require "test_helper"

# Agent env 01: the variables the config's [agents] env names, picked out of
# an environment, and what changed between two such picks.
class AgentEnvTest < Minitest::Test
  ENV_NOW = { "CLAUDE_CONFIG_DIR" => "/cfg", "EXAMPLE_TOKEN" => "t", "EXAMPLE_USER" => "u",
              "EXAMPLEX" => "x", "PATH" => "/bin", "EMPTY" => "" }.freeze

  def test_a_name_matches_itself_only
    assert_equal({ "CLAUDE_CONFIG_DIR" => "/cfg" }, Wf::AgentEnv.select(ENV_NOW, ["CLAUDE_CONFIG_DIR"]))
    assert_equal({}, Wf::AgentEnv.select(ENV_NOW, ["CLAUDE_CONFIG"]))
  end

  def test_a_star_matches_any_run_of_characters_including_none
    assert_equal({ "EXAMPLE_TOKEN" => "t", "EXAMPLE_USER" => "u" }, Wf::AgentEnv.select(ENV_NOW, ["EXAMPLE_*"]))
    assert_equal({ "EXAMPLE_TOKEN" => "t", "EXAMPLE_USER" => "u", "EXAMPLEX" => "x" },
                 Wf::AgentEnv.select(ENV_NOW, ["EXAMPLE*"]))
    assert_equal({ "EXAMPLE_TOKEN" => "t" }, Wf::AgentEnv.select(ENV_NOW, ["*_TOKEN"]))
    assert_equal({ "EXAMPLE_TOKEN" => "t" }, Wf::AgentEnv.select(ENV_NOW, ["EXAMPLE_*OKE*"]))
  end

  def test_names_match_case_sensitively
    assert_equal({}, Wf::AgentEnv.select(ENV_NOW, ["example_*", "path"]))
  end

  def test_an_empty_value_is_kept_as_it_was_set
    assert_equal({ "EMPTY" => "" }, Wf::AgentEnv.select(ENV_NOW, ["EMPTY"]))
  end

  def test_several_patterns_give_one_hash_in_name_order
    picked = Wf::AgentEnv.select(ENV_NOW, ["EMPTY", "EXAMPLE_*", "CLAUDE_CONFIG_DIR", "EXAMPLE_USER"])
    assert_equal %w[CLAUDE_CONFIG_DIR EMPTY EXAMPLE_TOKEN EXAMPLE_USER], picked.keys
  end

  def test_no_patterns_pick_nothing
    assert_equal({}, Wf::AgentEnv.select(ENV_NOW, []))
  end

  # 03 (owner): which multiplexer and pane a run is in is wf's to set; a run
  # never picks its mux server from the caller. A glob that matches them
  # still passes the rest.
  MUX = { "TMUX" => "/tmp/tmux-1/default,1,0", "TMUX_PANE" => "%1", "TMUX_TMPDIR" => "/tmp/t",
          "HERDR_ENV" => "1", "HERDR_WORKSPACE_ID" => "w", "HERDR_PANE_ID" => "p", "HERDR_BIN_PATH" => "/bin/herdr",
          "TMUX_EXTRA" => "kept", "CLAUDE_CONFIG_DIR" => "/cfg" }.freeze

  def test_mux_locating_variables_are_never_picked_even_by_name
    assert_equal({}, Wf::AgentEnv.select(MUX, %w[TMUX TMUX_PANE TMUX_TMPDIR HERDR_ENV HERDR_BIN_PATH]))
    assert_equal({ "CLAUDE_CONFIG_DIR" => "/cfg", "TMUX_EXTRA" => "kept" },
                 Wf::AgentEnv.select(MUX, %w[TMUX* HERDR_* *_ID *_PATH CLAUDE_CONFIG_DIR]))
    assert_equal({ "CLAUDE_CONFIG_DIR" => "/cfg", "TMUX_EXTRA" => "kept" }, Wf::AgentEnv.select(MUX, %w[*X* *R*]))
  end

  def test_a_reserved_name_is_still_a_valid_pattern
    %w[TMUX HERDR_* TMUX*].each { |p| assert Wf::AgentEnv.pattern?(p), p }
  end

  # 04b (owner): wf's own WF_*, PATH and XDG_* are wf's to set, so no use
  # of the whitelist (a launch, the record, a restore, the unit) picks them.
  def test_wfs_own_path_and_xdg_variables_are_never_picked
    env = { "WF_BASE" => "outer", "WF_RUN" => "r", "PATH" => "/bin", "XDG_STATE_HOME" => "/s",
            "XDG_CONFIG_HOME" => "/c", "CLAUDE_CONFIG_DIR" => "/cfg", "PATHX" => "kept" }
    assert_equal({ "CLAUDE_CONFIG_DIR" => "/cfg", "PATHX" => "kept" },
                 Wf::AgentEnv.select(env, %w[WF_* WF_RUN PATH* XDG_* XDG_STATE_HOME CLAUDE_CONFIG_DIR]))
    %w[WF_RUN PATH XDG_STATE_HOME TMUX HERDR_ENV].each { |n| assert Wf::AgentEnv.reserved?(n), n }
    %w[PATHX WFX XDG CLAUDE_CONFIG_DIR].each { |n| refute Wf::AgentEnv.reserved?(n), n }
  end

  def test_a_pattern_is_a_variable_name_with_stars
    %w[CLAUDE_CONFIG_DIR EXAMPLE_* *_TOKEN _X a1 A*B*].each { |p| assert Wf::AgentEnv.pattern?(p), p }
    ["*", "**", "", "1ABC", "A-B", "A B", "A=B", "A?", "A[B]", "A.B", "Ä"].each { |p| refute Wf::AgentEnv.pattern?(p), p.inspect }
  end

  def test_diff_names_what_changed_went_unset_or_was_added_without_values
    before = { "A" => "1", "B" => "2", "C" => "3", "E" => "" }
    now = { "A" => "1", "B" => "two", "D" => "4", "E" => "" }
    diff = Wf::AgentEnv.diff(before, now)
    assert_equal %w[B], diff.changed
    assert_equal %w[C], diff.unset
    assert_equal %w[D], diff.added
    refute diff.empty?
  end

  def test_an_empty_value_differs_from_unset
    diff = Wf::AgentEnv.diff({ "A" => "" }, { "A" => "x" })
    assert_equal %w[A], diff.changed
    diff = Wf::AgentEnv.diff({ "A" => "" }, {})
    assert_equal %w[A], diff.unset
  end

  def test_the_same_pick_is_an_empty_diff
    diff = Wf::AgentEnv.diff({ "B" => "2", "A" => "1" }, { "A" => "1", "B" => "2" })
    assert diff.empty?
    assert_equal [[], [], []], [diff.changed, diff.unset, diff.added]
  end

  def test_diff_lists_names_in_order
    diff = Wf::AgentEnv.diff({ "Z" => "1", "Y" => "1" }, { "X" => "1", "W" => "1" })
    assert_equal %w[Y Z], diff.unset
    assert_equal %w[W X], diff.added
  end
end

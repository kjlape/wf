# frozen_string_literal: true

require "test_helper"
require_relative "support/acceptance"

# The repo's own `cycle` workflow (workflow.rb), driven through the real
# bin/cycle pick with stub tests and a stub deliver. The stub deliver stands in
# for dev's Status: edit landing on master: it marks the first iteration that
# is not started as done, and reports a per-iteration sha. Its output is
# scriptable per call: line N of deliver-says, when not empty, is what the
# Nth delivery prints instead, with exit 2 (a "behind: " or "not delivered: ").
# A call with --gate (deliver_gate, from the main checkout) is logged in
# <git common dir>/gate-calls and says so in its delivered line.
class CycleWorkflowTest < Minitest::Test
  include WfTestHelpers
  include PlayScript

  ROOT = File.expand_path("..", __dir__)
  DELIVER = <<~SH
    #!/bin/sh
    common=$(git rev-parse --path-format=absolute --git-common-dir)
    n=$(( $(cat "$common/deliver-calls" 2>/dev/null || echo 0) + 1 ))
    suffix=
    [ "${1-}" != --gate ] || { echo "$PWD" >> "$common/gate-calls"; suffix=" (gate change approved by the owner)"; }
    echo "$n" > "$common/deliver-calls"
    says=$(sed -n "${n}p" "$(git rev-parse --show-toplevel)/deliver-says")
    [ -z "$says" ] || { echo "$says"; exit 2; }
    f=$(grep -l '^Status: not started' cycles/alpha/0[1-9]-*.md 2>/dev/null | head -1)
    [ -z "$f" ] || sed -i 's/^Status: not started\\./Status: done./' "$f"
    echo "delivered wf/x to master at $(basename "${f:-00}" | cut -c1-2)abcdef$suffix"
  SH

  # The main checkout's bin/gate-diff (callable run:, not pinned): logs its
  # calls in <git common dir>/gate-diff-calls and prints a fixed diff.
  GATE_DIFF = <<~SH
    #!/bin/sh
    echo "$PWD" >> "$(git rev-parse --path-format=absolute --git-common-dir)/gate-diff-calls"
    echo "+the gate diff"
  SH

  GATE = "not delivered: the change touches the delivery gate, which only the owner merges: bin/test"
  DIRTY = "not delivered: the worktree has uncommitted changes, so the tested files are not the committed ones"
  DONE_OFFER = "done: you have done it; your text is the note, and wf sets its Status: to done (<note>) and picks " \
               "the next slice"
  AGAIN_OFFER = "again: check its Status: again (after you set it yourself); pick the next slice if it is done"
  BEHIND = "behind: master moved to 1234567 since the branch left it; rebase onto master and test again"

  def files(second_status: "not started.", second_tail: "", deliver_says: [])
    {
      "workflow.rb" => File.read(File.join(ROOT, "workflow.rb")),
      "bin/cycle" => File.read(File.join(ROOT, "bin/cycle")),
      "bin/test" => "#!/bin/sh\necho pass\n",
      "bin/deliver" => DELIVER,
      "bin/gate-diff" => GATE_DIFF,
      "deliver-says" => deliver_says.map { |l| "#{l}\n" }.join,
      "cycles/alpha/00-overview.md" => "# alpha\n",
      "cycles/alpha/01-one.md" => "# 01\n\nStatus: not started.\n",
      "cycles/alpha/02-two.md" => "# 02: two\n\nStatus: #{second_status}\n\n## Goal\n\nMake the second thing.\n#{second_tail}"
    }
  end

  def post(exit, text) = turn_with({ "post" => { "exit" => exit, "text" => text } })
  def owner(exit, text) = [{ "post" => { "as" => "owner", "exit" => exit, "text" => text } }]
  def entered(events) = events.select { |e| e["type"] == "step.entered" }.map { |e| e["payload"]["to"] }

  def play_cycle(script, **opts, &)
    f = files(**opts)
    play({ "run" => { "workflow" => "cycle", "request" => "alpha" } }.merge(script),
         workflow: f.delete("workflow.rb"), files: f, &)
  end

  # Two iterations: a review bounce in the first, a question for the owner in
  # the second, then pick reports the cycle complete and the run ends done.
  def test_a_cycle_builds_every_iteration_and_asks_the_owner_a_question
    script = {
      "roles" => {
        "dev" => { "on_prompt" => [post("done", "v1"), post("done", "v2"),
                                   post("blocked", "A1 or A2?"), post("done", "built 02")] },
        "reviewer" => { "on_prompt" => [post("changes", "rename it"), post("approve", "ok"), post("approve", "ok")] }
      },
      "owner" => { "on_turn" => [owner("continue", "use A1")] }
    }
    play_cycle(script) do |at, events|
      assert_equal %w[pick_1 build_1 review_1 build_1 review_1 verify_1 deliver_1
                      pick_2 build_2 question_2 build_2 review_2 verify_2 deliver_2 pick_3 done], entered(events)
      assert_equal({ "cause" => "done", "rc" => 0 }, events.last["payload"])
      pinned = events.find { |e| e["type"] == "script.pinned" && e["payload"]["script"] == "pick" }
      assert_equal ["bin/cycle"], pinned["payload"]["files"].map { |f| f["path"] }

      prompts = at.adapter.prompts
      assert_includes prompts.find { |p| p[:role] == "dev" }[:text],
                      "Build cycles/alpha/01-one.md. Read cycles/alpha/00-overview.md first."
      reviews = prompts.select { |p| p[:role] == "reviewer" }.map { |p| p[:text] }
      assert_equal 3, reviews.size
      reviews.each { |r| assert_includes r, "Only this iteration: git diff master...HEAD." }
      last_build = prompts.select { |p| p[:role] == "dev" }.last[:text]
      assert_includes last_build, "Build cycles/alpha/02-two.md."
      assert_includes last_build, "use A1"
      # shows: (prompt-shaping 04): review_N sees its build only; build_N sees
      # only what sent it back; pick_N, a passing verify_N and deliver_N go nowhere.
      builds = prompts.select { |p| p[:role] == "dev" }.map { |p| p[:text] }
      refute_includes builds[0], "Earlier steps"
      assert_includes builds[1], "rename it"
      refute_includes builds[2], "Earlier steps"
      refute_includes last_build, "A1 or A2?"
      assert_equal %w[v1 v2 built], reviews.map { |r| r[/Earlier steps.*?\n.*?(v1|v2|built)/m, 1] }
      (builds + reviews).each do |t|
        refute_match(/^### (pick|verify|deliver)_/, t)
        refute_includes t, "delivered wf/x"
        refute_includes t, "exit=pass"
      end
    end
  end

  # An iteration whose Status: says it waits on the owner is a checkpoint;
  # stop ends the run halted, and no agent starts on it. The prompt's first
  # line says what it asks (the inbox shows only that line).
  def test_an_owner_iteration_is_a_checkpoint_and_stop_halts_the_cycle
    script = {
      "roles" => { "dev" => { "on_prompt" => [post("done", "v1")] },
                   "reviewer" => { "on_prompt" => [post("approve", "ok")] } },
      "owner" => { "on_turn" => [owner("stop", "not yet")] }
    }
    play_cycle(script, second_status: "not started. Needs the owner's decision.") do |at, events|
      assert_equal %w[pick_1 build_1 review_1 verify_1 deliver_1 pick_2 checkpoint_2], entered(events)
      assert_equal 1, at.adapter.prompts.count { |p| p[:role] == "dev" }
      assert_equal({ "cause" => "blocked", "reason" => "halted",
                     "message" => "the owner stopped the cycle at checkpoint_2", "rc" => 1 }, events.last["payload"])
      checkpoint = events.find { |e| e["type"] == "step.entered" && e["payload"]["to"] == "checkpoint_2" }
      assert_equal %w[done build again stop blocked], checkpoint["payload"]["exits"]
      prompt = owner_prompt(at)
      assert_equal "Slice 02 two waits on you: not started. Needs the owner's decision", prompt.lines.first.chomp
      assert_includes prompt, "Make the second thing."
      refute_includes prompt, "To run it yourself:"
      assert_equal [DONE_OFFER, "build: dev builds this slice now (your text goes to dev)", AGAIN_OFFER,
                    "stop: end the cycle"], prompt.lines.last(4).map(&:chomp)
      refute_includes prompt, "Build cycles/alpha/02-two.md"
    end
  end

  # A slice the owner runs by hand: dev cannot run it, so build is not offered.
  def test_a_by_hand_checkpoint_offers_done_again_and_stop
    script = {
      "roles" => { "dev" => { "on_prompt" => [post("done", "v1")] },
                   "reviewer" => { "on_prompt" => [post("approve", "ok")] } },
      "owner" => { "on_turn" => [owner("stop", "later")] }
    }
    run = "\n## The run\n\n```sh\nexe/wf run fix \"try it\"\n```\n"
    play_cycle(script, second_status: "not started. Run by hand by the owner.", second_tail: run) do |at, events|
      checkpoint = events.find { |e| e["type"] == "step.entered" && e["payload"]["to"] == "checkpoint_2" }
      assert_equal %w[done again stop blocked], checkpoint["payload"]["exits"]
      prompt = owner_prompt(at)
      assert_equal "Slice 02 two waits on you: not started. Run by hand by the owner", prompt.lines.first.chomp
      assert_includes prompt, "To run it yourself:\nexe/wf run fix \"try it\"\n"
      refute_includes prompt, "build:"
      assert_equal [DONE_OFFER, AGAIN_OFFER, "stop: end the cycle"], prompt.lines.last(3).map(&:chomp)
    end
  end

  BY_HAND = "not started. Run by hand by the owner."

  # The git identity mark commits with, unsigned, whatever the owner's config.
  def with_git_identity
    saved = AcceptanceRun::GIT_ENV.keys.to_h { |k| [k, ENV.fetch(k, nil)] }
    ENV.update(AcceptanceRun::GIT_ENV)
    yield
  ensure
    ENV.update(saved)
  end

  def worktree(events) = events.find { |e| e["type"] == "worktree.created" }["payload"]["path"]

  def git_in(dir, *args)
    out, err, st = Open3.capture3(AcceptanceRun::GIT_ENV, "git", "-C", dir, *args)
    raise "git #{args.join(" ")}: #{err}" unless st.success?

    out
  end

  # done at a by-hand checkpoint: mark_N sets the Status: and commits it,
  # deliver_N delivers that commit, and pick_(N+1) goes on; dev never builds it.
  def test_done_at_a_checkpoint_marks_delivers_and_picks_the_next_slice
    script = {
      "roles" => { "dev" => { "on_prompt" => [post("done", "v1")] },
                   "reviewer" => { "on_prompt" => [post("approve", "ok")] } },
      "owner" => { "on_turn" => [owner("done", "ran it by hand;\nlooked fine")] }
    }
    with_git_identity do
      play_cycle(script, second_status: BY_HAND) do |at, events|
        assert_equal %w[pick_1 build_1 review_1 verify_1 deliver_1 pick_2 checkpoint_2 mark_2 deliver_2 pick_3 done],
                     entered(events)
        assert_equal({ "cause" => "done", "rc" => 0 }, events.last["payload"])
        assert_equal 1, at.adapter.prompts.count { |p| p[:role] == "dev" }
        mark = events.find { |e| e["type"] == "script.started" && e["payload"]["step"] == "mark_2" }
        assert_equal "bin/cycle mark", mark["payload"]["command"]
        input = JSON.parse(at.store.blob(at.events.find { |e| e["type"] == "script.started" && e["payload"]["step"] == "mark_2" }["payload"]["input_ref"]))
        assert_equal({ "pick" => "Build cycles/alpha/02-two.md. Read cycles/alpha/00-overview.md first.",
                       "note" => "ran it by hand;\nlooked fine" }, input["input"])
        dir = worktree(at.events)
        assert_equal "cycles: alpha 02 done (marked at checkpoint)\n", git_in(dir, "log", "-1", "--format=%s")
        assert_match(/^Status: done \(ran it by hand; looked fine\)\.$/, File.read(File.join(dir, "cycles/alpha/02-two.md")))
      end
    end
  end

  # A mark whose delivery is behind goes back to build_N, as any delivery
  # does: dev rebases onto master, and review and tests run again.
  def test_a_behind_delivery_after_a_mark_goes_back_to_build
    script = {
      "roles" => { "dev" => { "on_prompt" => [post("done", "v1"), post("done", "rebased")] },
                   "reviewer" => { "on_prompt" => [post("approve", "ok"), post("approve", "ok")] } },
      "owner" => { "on_turn" => [owner("done", "")] }
    }
    with_git_identity do
      play_cycle(script, second_status: BY_HAND, deliver_says: ["", BEHIND]) do |at, events|
        assert_equal %w[pick_1 build_1 review_1 verify_1 deliver_1 pick_2 checkpoint_2 mark_2 deliver_2
                        build_2 review_2 verify_2 deliver_2 pick_3 done], entered(events)
        build = at.adapter.prompts.select { |p| p[:role] == "dev" }.last[:text]
        assert_includes build, BEHIND
        assert_includes build, "its Status: is already marked done (mark_2)"
      end
    end
  end

  # A mark that fails halts the run with mark's message; nothing is delivered.
  def test_a_failed_mark_halts_with_its_message
    fake = "#!/bin/sh\n[ \"$1\" = mark ] || exec ruby bin/cycle-real \"$@\"\necho 'cycle: git commit failed: no'\nexit 1\n"
    script = {
      "roles" => { "dev" => { "on_prompt" => [post("done", "v1")] },
                   "reviewer" => { "on_prompt" => [post("approve", "ok")] } },
      "owner" => { "on_turn" => [owner("done", "x")] }
    }
    f = files(second_status: BY_HAND)
    f["bin/cycle-real"] = f["bin/cycle"]
    f["bin/cycle"] = fake
    play({ "run" => { "workflow" => "cycle", "request" => "alpha" } }.merge(script),
         workflow: f.delete("workflow.rb"), files: f) do |_at, events|
      assert_equal %w[pick_1 build_1 review_1 verify_1 deliver_1 pick_2 checkpoint_2 mark_2], entered(events)
      assert_equal({ "cause" => "blocked", "reason" => "halted",
                     "message" => "bin/cycle mark failed: cycle: git commit failed: no", "rc" => 1 }, events.last["payload"])
    end
  end

  def owner_prompt(at)
    at.normalized_events.find { |e| e["type"] == "turn.started" && e["payload"]["role"] == "owner" }["payload"]["prompt"]
  end

  # Three rounds without delivery ask the owner before a fourth.
  def test_three_rounds_without_delivery_ask_the_owner
    script = {
      "roles" => { "dev" => { "on_prompt" => [post("done", "v")] * 3 },
                   "reviewer" => { "on_prompt" => [post("changes", "again")] * 3 } },
      "owner" => { "on_turn" => [owner("stop", "enough")] }
    }
    play_cycle(script) do |_at, events|
      assert_equal %w[pick_1] + (%w[build_1 review_1] * 3) + %w[rounds_1], entered(events)
      assert_equal "the owner stopped the cycle at rounds_1", events.last["payload"]["message"]
    end
  end

  def play_fix(script, deliver_says:, &)
    f = files(deliver_says: deliver_says)
    play({ "run" => { "workflow" => "fix", "request" => "do it" } }.merge(script), workflow: f.delete("workflow.rb"),
                                                                                   files: f, &)
  end

  # A behind delivery sends fix back to build, through review and verify again.
  def test_fix_rebuilds_after_a_behind_delivery
    script = { "roles" => { "dev" => { "on_prompt" => [post("done", "v1"), post("done", "rebased")] },
                            "reviewer" => { "on_prompt" => [post("approve", "ok")] * 2 } } }
    play_fix(script, deliver_says: [BEHIND]) do |at, events|
      assert_equal %w[build review verify deliver build review verify deliver done], entered(events)
      assert_equal({ "cause" => "done", "rc" => 0 }, events.last["payload"])
      builds = at.adapter.prompts.select { |p| p[:role] == "dev" }.map { |p| p[:text] }
      assert_includes builds.first, "If the last delivery said behind, rebase the branch onto master first"
      assert_includes builds.last, BEHIND
    end
  end

  # The rebase round counts toward the 3-round cap (decision D).
  def test_fix_behind_three_times_halts_at_the_cap
    script = { "roles" => { "dev" => { "on_prompt" => [post("done", "v")] * 3 },
                            "reviewer" => { "on_prompt" => [post("approve", "ok")] * 3 } } }
    play_fix(script, deliver_says: [BEHIND] * 3) do |_at, events|
      assert_equal %w[build review verify deliver] * 3, entered(events)
      assert_equal "3 rounds without delivery; over to the owner", events.last["payload"]["message"]
    end
  end

  # Any other refusal still ends fix blocked: a halt with bin/deliver's
  # words, since Ruby has to see the exit to tell behind apart (decision B1).
  def test_fix_a_refusal_ends_the_run_blocked
    script = { "roles" => { "dev" => { "on_prompt" => [post("done", "v")] },
                            "reviewer" => { "on_prompt" => [post("approve", "ok")] } } }
    play_fix(script, deliver_says: [DIRTY]) do |_at, events|
      assert_equal %w[build review verify deliver], entered(events)
      assert_equal({ "cause" => "blocked", "reason" => "halted", "rc" => 1,
                     "message" => "deliver escalate: #{DIRTY}" },
                   events.last["payload"])
    end
  end

  # A blocked build goes to the owner; retry builds again, and dev's next
  # build sees the owner's text under Earlier steps.
  def test_fix_a_blocked_build_asks_the_owner_and_retry_builds_again
    script = { "roles" => { "dev" => { "on_prompt" => [post("blocked", "the signing key is locked"), post("done", "v1")] },
                            "reviewer" => { "on_prompt" => [post("approve", "ok")] } },
               "owner" => { "on_turn" => [owner("retry", "unlocked it")] } }
    play_fix(script, deliver_says: []) do |at, events|
      assert_equal %w[build unblock build review verify deliver done], entered(events)
      assert_equal({ "cause" => "done", "rc" => 0 }, events.last["payload"])
      ask = at.normalized_events.find { |e| e["type"] == "turn.started" && e["payload"]["role"] == "owner" }
      assert_includes ask["payload"]["prompt"], "build is blocked:\nthe signing key is locked"
      assert_includes ask["payload"]["prompt"], "retry: you fixed it, and your text goes to dev's next build"
      assert_includes ask["payload"]["prompt"], "stop: end the run."
      builds = at.adapter.prompts.select { |p| p[:role] == "dev" }.map { |p| p[:text] }
      assert_includes builds.last, "Earlier steps"
      assert_includes builds.last, "unlocked it"
    end
  end

  def test_fix_a_blocked_build_and_owner_stop_halts_naming_build
    script = { "roles" => { "dev" => { "on_prompt" => [post("blocked", "no way")] } },
               "owner" => { "on_turn" => [owner("stop", "leave it")] } }
    play_fix(script, deliver_says: []) do |_at, events|
      assert_equal %w[build unblock], entered(events)
      assert_equal({ "cause" => "blocked", "reason" => "halted", "rc" => 1,
                     "message" => "the owner stopped the run at build" }, events.last["payload"])
    end
  end

  def test_fix_a_blocked_review_asks_the_owner_and_retry_goes_back_to_build
    script = { "roles" => { "dev" => { "on_prompt" => [post("done", "v1"), post("done", "v2")] },
                            "reviewer" => { "on_prompt" => [post("blocked", "cannot read the diff"), post("approve", "ok")] } },
               "owner" => { "on_turn" => [owner("retry", "fixed perms")] } }
    play_fix(script, deliver_says: []) do |_at, events|
      assert_equal %w[build review unblock build review verify deliver done], entered(events)
      assert_equal({ "cause" => "done", "rc" => 0 }, events.last["payload"])
    end
  end

  def test_gated_a_blocked_build_retry_still_asks_approve_before_deliver
    script = { "roles" => { "dev" => { "on_prompt" => [post("blocked", "need a login"), post("done", "v1")] },
                            "reviewer" => { "on_prompt" => [post("approve", "ok")] } },
               "owner" => { "on_turn" => [owner("retry", "logged in"), owner("approve", "ship it")] } }
    f = files
    play({ "run" => { "workflow" => "gated", "request" => "do it" } }.merge(script),
         workflow: f.delete("workflow.rb"), files: f) do |_at, events|
      assert_equal %w[build unblock build review verify approve deliver done], entered(events)
      assert_equal({ "cause" => "done", "rc" => 0 }, events.last["payload"])
    end
  end

  def test_cycle_behind_goes_back_to_build_not_to_the_owner
    script = { "roles" => { "dev" => { "on_prompt" => [post("done", "v1"), post("done", "rebased")] },
                            "reviewer" => { "on_prompt" => [post("approve", "ok")] * 2 } } }
    play_cycle(script, second_status: "done.", deliver_says: [BEHIND]) do |at, events|
      assert_equal %w[pick_1 build_1 review_1 verify_1 deliver_1 build_1 review_1 verify_1 deliver_1 pick_2 done],
                   entered(events)
      assert_includes at.adapter.prompts.select { |p| p[:role] == "dev" }.last[:text], BEHIND
      at.adapter.prompts.select { |p| p[:role] == "reviewer" }.each do |p|
        assert_includes p[:text], "Only this iteration: git diff master...HEAD."
      end
    end
  end

  def test_cycle_a_refusal_still_asks_the_owner
    script = { "roles" => { "dev" => { "on_prompt" => [post("done", "v1")] },
                            "reviewer" => { "on_prompt" => [post("approve", "ok")] } },
               "owner" => { "on_turn" => [owner("stop", "I will look")] } }
    play_cycle(script, second_status: "done.", deliver_says: [DIRTY]) do |_at, events|
      assert_equal %w[pick_1 build_1 review_1 verify_1 deliver_1 undelivered_1], entered(events)
      assert_equal "the owner stopped the cycle at undelivered_1", events.last["payload"]["message"]
    end
  end

  def approve_and_ship = { "roles" => { "dev" => { "on_prompt" => [post("done", "v1")] },
                                        "reviewer" => { "on_prompt" => [post("approve", "ok")] } } }

  def gate_calls(at) = File.read(File.join(at.tmp, ".git", "gate-calls")).lines.map(&:chomp)
  def gate_called?(at) = File.exist?(File.join(at.tmp, ".git", "gate-calls"))
  def gate_diff_called?(at) = File.exist?(File.join(at.tmp, ".git", "gate-diff-calls"))

  def edits_deliver = { "dev" => { "on_prompt" => [turn_with({ "write" => { "path" => "bin/deliver",
                                                                             "text" => "#!/bin/sh\nexit 0\n" } },
                                                             { "post" => { "exit" => "done", "text" => "v1" } })] },
                        "reviewer" => { "on_prompt" => [post("approve", "ok")] } }

  # A gate refusal asks the owner, with deliver's text; merge runs the main
  # checkout's bin/deliver --gate (master's, not the branch's), and its
  # delivery ends the run done.
  def test_fix_a_gate_refusal_asks_the_owner_and_merge_delivers_it
    script = approve_and_ship.merge("owner" => { "on_turn" => [owner("merge", "read it, fine")] })
    play_fix(script, deliver_says: [GATE]) do |at, events|
      assert_equal %w[build review verify deliver gate deliver_gate done], entered(events)
      assert_equal({ "cause" => "done", "rc" => 0 }, events.last["payload"])
      prompt = owner_prompt(at)
      assert_equal "This change touches the delivery gate; read it before you merge:", prompt.lines.first.chomp
      assert_includes prompt, GATE
      assert_equal "merge: deliver it to master now. stop: end the run; nothing is merged.", prompt.lines.last.chomp
      gate = events.find { |e| e["type"] == "step.entered" && e["payload"]["to"] == "gate" }
      assert_equal %w[merge stop blocked], gate["payload"]["exits"]
      started = events.select { |e| e["type"] == "script.started" }.map { |e| e["payload"]["command"] }
      assert_equal "TESTDIR/bin/deliver --gate", started.last
      assert_equal 1, gate_calls(at).size
      refute events.any? { |e| e["type"] == "script.pinned" && e["payload"]["script"] == "deliver_gate" },
             "a callable run: is not pinned"
    end
  end

  def test_fix_owner_stop_at_the_gate_halts_and_merges_nothing
    script = approve_and_ship.merge("owner" => { "on_turn" => [owner("stop", "not this")] })
    play_fix(script, deliver_says: [GATE]) do |at, events|
      assert_equal %w[build review verify deliver gate], entered(events)
      assert_equal({ "cause" => "blocked", "reason" => "halted", "rc" => 1,
                     "message" => "the owner stopped the run at the gate" }, events.last["payload"])
      refute gate_called?(at), "bin/deliver --gate never ran"
      assert_equal 1, at.git("rev-list", "--count", "main").to_i, "the main checkout's branch did not move"
    end
  end

  # A change to bin/deliver itself: the runner refuses the pinned script,
  # and that refusal reaches the owner's gate step too.
  def test_fix_a_pinned_deliver_refusal_reaches_the_gate
    script = { "roles" => edits_deliver, "owner" => { "on_turn" => [owner("merge", "fine")] } }
    play_fix(script, deliver_says: []) do |at, events|
      assert_equal %w[build review verify deliver gate_diff gate deliver_gate done], entered(events)
      assert events.any? { |e| e["type"] == "script.refused" }
      prompt = owner_prompt(at)
      assert_match(/^wf: not run: bin\/deliver .*changed since the run started/, prompt)
      assert_includes prompt, "+the gate diff"
      assert_equal 1, gate_calls(at).size
      started = events.select { |e| e["type"] == "script.started" }.map { |e| e["payload"]["command"] }
      assert_includes started, "TESTDIR/bin/gate-diff"
      refute events.any? { |e| e["type"] == "script.pinned" && e["payload"]["script"] == "gate_diff" },
             "a callable run: is not pinned"
    end
  end

  # A refusal by bin/deliver already carries the gate diff: no gate_diff step.
  def test_fix_a_gate_touching_refusal_does_not_run_gate_diff
    script = approve_and_ship.merge("owner" => { "on_turn" => [owner("stop", "no")] })
    play_fix(script, deliver_says: [GATE]) do |at, events|
      assert_equal %w[build review verify deliver gate], entered(events)
      refute gate_diff_called?(at)
    end
  end

  def test_cycle_a_pinned_deliver_refusal_runs_gate_diff_n_before_gate_n
    script = { "roles" => edits_deliver, "owner" => { "on_turn" => [owner("merge", "fine")] } }
    play_cycle(script, second_status: "done.") do |at, events|
      assert_equal %w[pick_1 build_1 review_1 verify_1 deliver_1 gate_diff_1 gate_1 deliver_gate_1 pick_2 done],
                   entered(events)
      prompt = owner_prompt(at)
      assert_match(/^wf: not run: bin\/deliver .*changed since the run started/, prompt)
      assert_includes prompt, "+the gate diff"
    end
  end

  def test_cycle_a_gate_touching_refusal_does_not_run_gate_diff_n
    script = approve_and_ship.merge("owner" => { "on_turn" => [owner("stop", "no")] })
    play_cycle(script, second_status: "done.", deliver_says: [GATE]) do |at, events|
      assert_equal %w[pick_1 build_1 review_1 verify_1 deliver_1 gate_1], entered(events)
      refute gate_diff_called?(at)
    end
  end

  # A behind deliver_gate goes back to build, as a delivery does.
  def test_fix_a_behind_deliver_gate_goes_back_to_build
    script = { "roles" => { "dev" => { "on_prompt" => [post("done", "v1"), post("done", "rebased")] },
                            "reviewer" => { "on_prompt" => [post("approve", "ok")] * 2 } },
               "owner" => { "on_turn" => [owner("merge", "fine")] } }
    play_fix(script, deliver_says: [GATE, BEHIND]) do |_at, events|
      assert_equal %w[build review verify deliver gate deliver_gate build review verify deliver done], entered(events)
    end
  end

  def test_fix_a_failing_deliver_gate_halts_with_its_text
    script = approve_and_ship.merge("owner" => { "on_turn" => [owner("merge", "fine")] })
    play_fix(script, deliver_says: [GATE, DIRTY]) do |_at, events|
      assert_equal %w[build review verify deliver gate deliver_gate], entered(events)
      assert_equal "deliver_gate escalate: #{DIRTY}", events.last["payload"]["message"]
    end
  end

  def test_cycle_a_gate_refusal_asks_the_owner_at_gate_n
    script = approve_and_ship.merge("owner" => { "on_turn" => [owner("merge", "fine")] })
    play_cycle(script, second_status: "done.", deliver_says: [GATE]) do |at, events|
      assert_equal %w[pick_1 build_1 review_1 verify_1 deliver_1 gate_1 deliver_gate_1 pick_2 done], entered(events)
      assert_equal "This change touches the delivery gate; read it before you merge:", owner_prompt(at).lines.first.chomp
      assert_equal 1, gate_calls(at).size
    end
  end

  def test_cycle_owner_stop_at_gate_n_halts
    script = approve_and_ship.merge("owner" => { "on_turn" => [owner("stop", "no")] })
    play_cycle(script, second_status: "done.", deliver_says: [GATE]) do |at, events|
      assert_equal %w[pick_1 build_1 review_1 verify_1 deliver_1 gate_1], entered(events)
      assert_equal "the owner stopped the run at the gate", events.last["payload"]["message"]
      refute gate_called?(at)
    end
  end
end

# wf on wf (dogfooding). Each run gets its own worktree on branch wf/<run>.
#   wf run fix   "..."   delivers on a passing review plus passing tests.
#   wf run gated "..."   also waits for the owner to approve before delivering
#                        (answer with wf tui, or: wf answer approve|changes "<text>").
#   wf run cycle <cycle> builds every iteration of cycles/<cycle>/ in order,
#                        unattended, asking the owner only when it has to
#                        (bin/cycle run all starts it for the current cycle).
# bin/deliver refuses (and the run ends blocked, for the owner) when it cannot,
# except for a change to the delivery gate (workflow.rb or bin/): that refusal,
# with the gate diff, or the runner's refusal of a changed, pinned bin/deliver
# ("wf: not run:"), goes to the owner's gate step (gate_N in cycle). After a
# pin refusal, which carries no diff, gate_diff (gate_diff_N) first runs the
# main checkout's bin/gate-diff, so the owner always reads the gate diff. merge
# runs deliver_gate: the main checkout's (master's, trusted) bin/deliver --gate,
# which skips only the gate check. Both run: values are callable, so they are
# not pinned to the branch's copy, and both find the main checkout from the
# launch context's repo_root (the repo's top level, wherever wf run started).
# stop ends the run with nothing merged. Only this trusted
# workflow calls --gate, and only after the owner's signed merge.
# When master has moved since the branch left it, bin/deliver says "behind: "
# (exit 2, decision B1) and the run goes back to build: dev rebases onto
# master, and review and tests run again. That round counts toward the cap.
wf_version "0.6.0"
worktree
agent :dev,      launch: "claude --model sonnet"
agent :reviewer, launch: "claude --model opus"
script :tests,   run: "bin/test"
script :deliver, run: "bin/deliver"
script :pick,    run: "bin/cycle pick"
script :mark,    run: "bin/cycle mark"
# Review is promoted to rung R3 (cycle hardening-and-promotion 04): the
# pre-check decides a review only by the diff's shape (empty: changes; only
# Markdown, no Status: line: approve) and hands every other one to the
# reviewer, with why. Check a rule change with: wf agree review bin/review-precheck
# To hand review back to the reviewer alone, set the review steps' by: to :reviewer.
script :precheck, run: "bin/review-precheck", fallback: :reviewer
# The main checkout's (master's) scripts: callable, so not pinned to the branch.
main_checkout = ->(ctx, script) { Shellwords.escape(File.join(ctx.repo_root, script)) }
script :deliver_gate, run: ->(ctx) { "#{main_checkout.(ctx, "bin/deliver")} --gate" }
script :gate_diff,    run: ->(ctx) { main_checkout.(ctx, "bin/gate-diff") }
human :owner

rebase = "If the last delivery said behind, rebase the branch onto master first and resolve any conflicts."

# A delivery the gate refused, by bin/deliver or by the runner's pin check.
gate_refused = lambda do |shipped|
  shipped.exit == :escalate &&
    shipped.text.start_with?("not delivered: the change touches the delivery gate", "wf: not run:")
end

# The owner reads the gate change; merge delivers it with deliver_gate, whose
# result comes back for the caller to treat as a delivery's. bin/deliver's
# refusal carries the gate diff; the runner's pin refusal does not, so
# gate_diff prints it first.
at_the_gate = proc do |shipped, gate, gate_diff, deliver|
  said = shipped.text.strip
  if said.start_with?("wf: not run:")
    diff = step gate_diff, by: :gate_diff, exits: [:done, :escalate, :failed]
    said = "#{said}\n#{diff.text.strip}"
  end
  ok = step gate, by: :owner, exits: [:merge, :stop],
                  prompt: "This change touches the delivery gate; read it before you merge:\n" \
                          "#{said}\nmerge: deliver it to master now. stop: end the run; nothing is merged."
  halt "the owner stopped the run at the gate" if ok.exit == :stop
  step deliver, by: :deliver_gate, exits: [:done, :escalate, :failed]
end

# The one loop both workflows run; gated adds the owner's approval before
# delivering. At most 3 rounds: the check sees 0, 1, 2 earlier builds, then
# halts the 4th. A behind delivery goes round again; a gate refusal goes to
# the owner's gate step; any other refusal or failure ends the run blocked. A blocked build or review goes to the owner
# (unblock): retry goes round again, as a round, and the owner's text reaches
# dev's next build under "Earlier steps"; stop ends the run.
# What each turn is shown (shows:, cycle prompt-shaping 04): review, its build
# only. build, only what sent it back (sent_back, which each next sets), and
# nothing on the first round: the review that asked for changes or was
# blocked, the failed verify, the owner's unblock or approve text, a behind
# delivery. A passing verify and a delivery go nowhere.
build_until_delivered = proc do |gated|
  sent_back = []
  unblocked = lambda do |said|
    ok = step :unblock, by: :owner, exits: [:retry, :stop],
                        prompt: "#{said.step} is blocked:\n#{said.text.strip}\nretry: you fixed it, and your text " \
                                "goes to dev's next build. stop: end the run."
    halt "the owner stopped the run at #{said.step}" if ok.exit == :stop
    ok
  end

  loop do
    halt "#{entries(:build)} rounds without delivery; over to the owner" if entries(:build) >= 3
    build = step :build, by: :dev, exits: [:done, :blocked], shows: sent_back,
                         prompt: "Implement the request. Commit your work on the run's branch. #{rebase}"
    next sent_back = [unblocked.(build)] if build.exit == :blocked

    review = step :review, by: :precheck, prompt: "Review the change for correctness.", shows: [build],
                           exits: [:approve, :changes, :blocked]
    next sent_back = [review, unblocked.(review)] if review.exit == :blocked
    next sent_back = [review] if review.exit == :changes
    tests = step :verify, by: :tests, exits: [:done, :failed]
    next sent_back = [tests] if tests.exit == :failed

    if gated
      ok = step :approve, by: :owner, prompt: "Deliver it, or send it back with changes?", exits: [:approve, :changes]
      next sent_back = [ok] if ok.exit == :changes
    end
    shipped = step :deliver, by: :deliver, exits: [:done, :escalate, :failed]
    shipped = instance_exec(shipped, :gate, :gate_diff, :deliver_gate, &at_the_gate) if gate_refused.(shipped)
    break if shipped.exit == :done
    next sent_back = [shipped] if shipped.exit == :escalate && shipped.text.start_with?("behind: ")

    halt "#{shipped.step} #{shipped.exit}: #{shipped.text.strip}"
  end
end

workflow(:fix, description: "Build a change from a request and deliver it") { instance_exec(false, &build_until_delivered) }
workflow(:gated, description: "Like fix, but the owner approves before it is delivered") { instance_exec(true, &build_until_delivered) }

# One run builds a whole cycle: pick the next iteration, build it until it is
# delivered, repeat until bin/cycle pick says the cycle is complete. Step names
# carry the iteration's number, so entries and the step cap count per
# iteration. The owner is asked, never bypassed, when:
#   - the next iteration's Status: says it waits on the owner (checkpoint_N):
#     the prompt says which slice and why first, then its goal and command;
#     a slice run by hand (Status: says "by hand") is not offered build.
#     done runs mark_N (bin/cycle mark, given pick's request line and the
#     owner's text as its input:), which sets the Status: to done (<text>)
#     and commits it on the branch; that commit is delivered as an
#     iteration's is (behind goes to build_N, where dev only rebases), and
#     a failed mark halts the run. again picks once more, for a Status: the
#     owner set by hand;
#   - dev runs `wf blocked` with a question (question_N);
#   - 3 rounds have not delivered (rounds_N);
#   - bin/deliver refuses for the gate (gate_N; merge runs deliver_gate_N,
#     and anything but done or behind from it halts the run);
#   - bin/deliver refuses otherwise or fails (undelivered_N).
# A behind delivery goes back to build_N instead, and counts as a round.
# What each turn is shown (shows:, cycle prompt-shaping 04): review_N, its
# build_N only. build_N, only what sent it back, and nothing on the first
# round: the review_N that asked for changes, the failed verify_N, a behind
# deliver_N, and the owner's checkpoint_N, question_N or rounds_N text. It is
# kept in sent_back, which each next sets. pick_N, a passing verify_N and
# deliver_N go nowhere; the owner's gate and undelivered steps are shown
# only the result they ask about, in their prompt.
# Reviewers see `git diff master...HEAD`: from the merge base, so only this
# iteration's commits, rebased or not, since every earlier one is on master.
# Delivers iteration n's branch as deliver_N, through the gate when it
# refuses for it; returns the behind delivery (back to build_N), or nil.
deliver_iteration = proc do |n|
  behind = nil
  loop do
    shipped = step :"deliver_#{n}", by: :deliver, exits: [:done, :escalate, :failed]
    gated = gate_refused.(shipped)
    if gated
      shipped = instance_exec(shipped, :"gate_#{n}", :"gate_diff_#{n}", :"deliver_gate_#{n}", &at_the_gate)
    end
    break if shipped.exit == :done
    break behind = shipped if shipped.exit == :escalate && shipped.text.start_with?("behind: ")
    halt "#{shipped.step} #{shipped.exit}: #{shipped.text.strip}" if gated

    again = step :"undelivered_#{n}", by: :owner, exits: [:retry, :stop],
                                      prompt: "#{shipped.text.strip}\nretry: you fixed it, deliver again. " \
                                              "stop: end the cycle."
    halt "the owner stopped the cycle at undelivered_#{n}" if again.exit == :stop
  end
  behind
end

workflow(:cycle, description: "Build every iteration of a cycle in order, unattended") do
  n = 0
  loop do
    n += 1
    pick = step :"pick_#{n}", by: :pick, exits: [:done, :escalate, :failed]
    halt "bin/cycle pick failed: #{pick.text.strip}" if pick.exit == :failed
    break if pick.text.start_with?("complete")

    request = pick.text.lines.first.strip
    marked = false
    sent_back = []
    if pick.exit == :escalate
      asked = pick.text.lines.drop(1).join.strip
      by_hand = asked.lines.first.to_s.split("waits on you:", 2).last.match?(/by hand/i)
      offered = {
        done: "done: you have done it; your text is the note, and wf sets its Status: to done (<note>) and " \
              "picks the next slice",
        build: "build: dev builds this slice now (your text goes to dev)",
        again: "again: check its Status: again (after you set it yourself); pick the next slice if it is done",
        stop: "stop: end the cycle"
      }
      offered.delete(:build) if by_hand
      ok = step :"checkpoint_#{n}", by: :owner, exits: offered.keys,
                                    prompt: "#{asked}\n\n#{offered.values.join("\n")}"
      halt "the owner stopped the cycle at checkpoint_#{n}" if ok.exit == :stop
      next if ok.exit == :again

      if ok.exit == :done
        mark = step :"mark_#{n}", by: :mark, exits: [:done, :failed], input: { pick: request, note: ok.text }
        halt "bin/cycle mark failed: #{mark.text.strip}" if mark.exit == :failed
        next unless (behind = instance_exec(n, &deliver_iteration))

        marked = true
        sent_back = [behind]
      else
        sent_back = [ok]
      end
    end

    loop do
      rounds = entries(:"build_#{n}")
      if rounds >= 3
        more = step :"rounds_#{n}", by: :owner, exits: [:continue, :stop],
                                    prompt: "#{request}\n#{rounds} rounds without delivery. continue: one more round " \
                                            "(your text goes to dev). stop: end the cycle."
        halt "the owner stopped the cycle at rounds_#{n}" if more.exit == :stop
        sent_back += [more]
      end
      todo = marked ? "#{request}\nThe owner did it by hand; its Status: is already marked done (mark_#{n}) " \
                      "on the branch. Build nothing else." : request
      build = step :"build_#{n}", by: :dev, exits: [:done, :blocked], shows: sent_back,
                                  prompt: "#{todo}\nCommit your work on the run's branch. #{rebase} If it needs " \
                                          "a decision only the owner can make, run wf blocked with the question."
      if build.exit == :blocked
        reply = step :"question_#{n}", by: :owner, exits: [:continue, :stop],
                                       prompt: "dev asks:\n#{build.text.strip}\ncontinue: answer it (your text goes " \
                                               "to dev). stop: end the cycle."
        halt "the owner stopped the cycle at question_#{n}" if reply.exit == :stop
        next sent_back = [reply]
      end
      review = step :"review_#{n}", by: :precheck, exits: [:approve, :changes], shows: [build],
                                    prompt: "Review this iteration's change for correctness (#{request}). " \
                                            "Only this iteration: git diff master...HEAD."
      next sent_back = [review] if review.exit == :changes

      tests = step :"verify_#{n}", by: :tests, exits: [:done, :failed]
      next sent_back = [tests] if tests.exit == :failed

      next sent_back = [behind] if (behind = instance_exec(n, &deliver_iteration))

      break
    end
  end
end

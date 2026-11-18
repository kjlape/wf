# wf on wf (dogfooding). Each run gets its own worktree on branch wf/<run>.
#   wf run fix   "..."   delivers on a passing review plus passing tests.
#   wf run gated "..."   also waits for the owner to approve before delivering
#                        (answer with wf tui, or: wf answer approve|changes "<text>").
#   wf run cycle <cycle> builds every iteration of cycles/<cycle>/ in order,
#                        unattended, asking the owner only when it has to
#                        (bin/cycle run all starts it for the current cycle).
# bin/deliver refuses (and the run ends blocked, for the owner) when it cannot.
# When master has moved since the branch left it, bin/deliver says "behind: "
# (exit 2, decision B1) and the run goes back to build: dev rebases onto
# master, and review and tests run again. That round counts toward the cap.
worktree
agent :dev,      launch: "claude"
agent :reviewer, launch: "claude"
script :tests,   run: "bin/test"
script :deliver, run: "bin/deliver"
script :pick,    run: "bin/cycle pick"
human :owner

rebase = "If the last delivery said behind, rebase the branch onto master first and resolve any conflicts."

# The one loop both workflows run; gated adds the owner's approval before
# delivering. At most 3 rounds: the check sees 0, 1, 2 earlier builds, then
# halts the 4th. A behind delivery goes round again; any other refusal or
# failure ends the run blocked. A blocked build or review goes to the owner
# (unblock): retry goes round again, as a round, and the owner's text reaches
# dev's next build under "Earlier steps"; stop ends the run.
build_until_delivered = proc do |gated|
  unblocked = lambda do |said|
    ok = step :unblock, by: :owner, exits: [:retry, :stop],
                        prompt: "#{said.step} is blocked:\n#{said.text.strip}\nretry: you fixed it, and your text " \
                                "goes to dev's next build. stop: end the run."
    halt "the owner stopped the run at #{said.step}" if ok.exit == :stop
  end

  loop do
    halt "#{entries(:build)} rounds without delivery; over to the owner" if entries(:build) >= 3
    build = step :build, by: :dev, exits: [:done, :blocked],
                         prompt: "Implement the request. Commit your work on the run's branch. #{rebase}"
    next unblocked.(build) if build.exit == :blocked

    review = step :review, by: :reviewer, prompt: "Review the change for correctness.",
                           exits: [:approve, :changes, :blocked]
    next unblocked.(review) if review.exit == :blocked
    next if review.exit == :changes
    tests = step :verify, by: :tests, exits: [:done, :failed]
    next if tests.exit == :failed

    if gated
      ok = step :approve, by: :owner, prompt: "Deliver it, or send it back with changes?", exits: [:approve, :changes]
      next if ok.exit == :changes
    end
    shipped = step :deliver, by: :deliver, exits: [:done, :escalate, :failed]
    break if shipped.exit == :done
    next if shipped.exit == :escalate && shipped.text.start_with?("behind: ")

    halt "deliver #{shipped.exit}: #{shipped.text.strip}"
  end
end

workflow(:fix)   { instance_exec(false, &build_until_delivered) }
workflow(:gated) { instance_exec(true, &build_until_delivered) }

# One run builds a whole cycle: pick the next iteration, build it until it is
# delivered, repeat until bin/cycle pick says the cycle is complete. Step names
# carry the iteration's number, so entries and the step cap count per
# iteration. The owner is asked, never bypassed, when:
#   - the next iteration's Status: says it waits on the owner (checkpoint_N):
#     the prompt says which slice and why first, then its goal and command;
#     a slice run by hand (Status: says "by hand") is not offered build;
#   - dev runs `wf blocked` with a question (question_N);
#   - 3 rounds have not delivered (rounds_N);
#   - bin/deliver refuses or fails (undelivered_N).
# A behind delivery goes back to build_N instead, and counts as a round.
# The owner's answer text reaches dev's next build under "Earlier steps".
# Reviewers see `git diff master...HEAD`: from the merge base, so only this
# iteration's commits, rebased or not, since every earlier one is on master.
workflow(:cycle) do
  n = 0
  loop do
    n += 1
    pick = step :"pick_#{n}", by: :pick, exits: [:done, :escalate, :failed]
    halt "bin/cycle pick failed: #{pick.text.strip}" if pick.exit == :failed
    break if pick.text.start_with?("complete")

    request = pick.text.lines.first.strip
    if pick.exit == :escalate
      asked = pick.text.lines.drop(1).join.strip
      by_hand = asked.lines.first.to_s.split("waits on you:", 2).last.match?(/by hand/i)
      offered = {
        build: "build: dev builds this slice now (your text goes to dev)",
        again: "again: you have done it and set its Status: to done; pick the next slice",
        stop: "stop: end the cycle"
      }
      offered.delete(:build) if by_hand
      ok = step :"checkpoint_#{n}", by: :owner, exits: offered.keys,
                                    prompt: "#{asked}\n\n#{offered.values.join("\n")}"
      halt "the owner stopped the cycle at checkpoint_#{n}" if ok.exit == :stop
      next if ok.exit == :again
    end

    loop do
      rounds = entries(:"build_#{n}")
      if rounds >= 3
        more = step :"rounds_#{n}", by: :owner, exits: [:continue, :stop],
                                    prompt: "#{request}\n#{rounds} rounds without delivery. continue: one more round " \
                                            "(your text goes to dev). stop: end the cycle."
        halt "the owner stopped the cycle at rounds_#{n}" if more.exit == :stop
      end
      build = step :"build_#{n}", by: :dev, exits: [:done, :blocked],
                                  prompt: "#{request}\nCommit your work on the run's branch. #{rebase} If it needs " \
                                          "a decision only the owner can make, run wf blocked with the question."
      if build.exit == :blocked
        reply = step :"question_#{n}", by: :owner, exits: [:continue, :stop],
                                       prompt: "dev asks:\n#{build.text.strip}\ncontinue: answer it (your text goes " \
                                               "to dev). stop: end the cycle."
        halt "the owner stopped the cycle at question_#{n}" if reply.exit == :stop
        next
      end
      review = step :"review_#{n}", by: :reviewer, exits: [:approve, :changes],
                                    prompt: "Review this iteration's change for correctness (#{request}). " \
                                            "Only this iteration: git diff master...HEAD."
      next if review.exit == :changes

      tests = step :"verify_#{n}", by: :tests, exits: [:done, :failed]
      next if tests.exit == :failed

      behind = false
      loop do
        shipped = step :"deliver_#{n}", by: :deliver, exits: [:done, :escalate, :failed]
        break if shipped.exit == :done
        break if (behind = shipped.exit == :escalate && shipped.text.start_with?("behind: "))

        again = step :"undelivered_#{n}", by: :owner, exits: [:retry, :stop],
                                          prompt: "#{shipped.text.strip}\nretry: you fixed it, deliver again. " \
                                                  "stop: end the cycle."
        halt "the owner stopped the cycle at undelivered_#{n}" if again.exit == :stop
      end
      next if behind

      break
    end
  end
end

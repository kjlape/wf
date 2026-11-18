# wf on wf (dogfooding). Each run gets its own worktree on branch wf/<run>.
#   wf run fix   "..."   delivers on a passing review plus passing tests.
#   wf run gated "..."   also waits for the owner to approve before delivering
#                        (answer with wf tui, or: wf answer approve|changes "<text>").
#   wf run cycle <cycle> builds every iteration of cycles/<cycle>/ in order,
#                        unattended, asking the owner only when it has to
#                        (bin/cycle run all starts it for the current cycle).
# bin/deliver refuses (and the run ends blocked, for the owner) when it cannot.
worktree
agent :dev,      launch: "claude"
agent :reviewer, launch: "claude"
script :tests,   run: "bin/test"
script :deliver, run: "bin/deliver"
script :pick,    run: "bin/cycle pick"
human :owner

# The one loop both workflows run; gated adds the owner's approval at the end.
# At most 3 rounds: the check sees 0, 1, 2 earlier builds, then halts the 4th.
build_until_delivered = proc do |gated|
  loop do
    halt "#{entries(:build)} rounds without delivery; over to the owner" if entries(:build) >= 3
    step :build, by: :dev, prompt: "Implement the request. Commit your work on the run's branch."
    review = step :review, by: :reviewer, prompt: "Review the change for correctness.",
                           exits: [:approve, :changes]
    next if review.exit == :changes
    tests = step :verify, by: :tests, exits: [:done, :failed]
    next if tests.exit == :failed
    break unless gated

    ok = step :approve, by: :owner, prompt: "Deliver it, or send it back with changes?", exits: [:approve, :changes]
    break if ok.exit == :approve
  end
  step :deliver, by: :deliver
end

workflow(:fix)   { instance_exec(false, &build_until_delivered) }
workflow(:gated) { instance_exec(true, &build_until_delivered) }

# One run builds a whole cycle: pick the next iteration, build it until it is
# delivered, repeat until bin/cycle pick says the cycle is complete. Step names
# carry the iteration's number, so entries and the step cap count per
# iteration. The owner is asked, never bypassed, when:
#   - the next iteration's Status: says it waits on the owner (checkpoint_N);
#   - dev runs `wf blocked` with a question (question_N);
#   - 3 rounds have not delivered (rounds_N);
#   - bin/deliver refuses or fails (undelivered_N).
# The owner's answer text reaches dev's next build under "Earlier steps".
workflow(:cycle) do
  since = nil # the commit the previous iteration delivered
  n = 0
  loop do
    n += 1
    pick = step :"pick_#{n}", by: :pick, exits: [:done, :escalate, :failed]
    halt "bin/cycle pick failed: #{pick.text.strip}" if pick.exit == :failed
    break if pick.text.start_with?("complete")

    request = pick.text.lines.first.strip
    if pick.exit == :escalate
      ok = step :"checkpoint_#{n}", by: :owner, exits: [:build, :again, :stop],
                                    prompt: "#{pick.text.strip}\nbuild: dev builds it now (your text goes to dev). " \
                                            "again: you handled it (set its Status:), pick again. stop: end the cycle."
      halt "the owner stopped the cycle at checkpoint_#{n}" if ok.exit == :stop
      next if ok.exit == :again
    end

    diff = since ? "git diff #{since}..HEAD" : "git diff $WF_BASE"
    loop do
      rounds = entries(:"build_#{n}")
      if rounds >= 3
        more = step :"rounds_#{n}", by: :owner, exits: [:continue, :stop],
                                    prompt: "#{request}\n#{rounds} rounds without delivery. continue: one more round " \
                                            "(your text goes to dev). stop: end the cycle."
        halt "the owner stopped the cycle at rounds_#{n}" if more.exit == :stop
      end
      build = step :"build_#{n}", by: :dev, exits: [:done, :blocked],
                                  prompt: "#{request}\nCommit your work on the run's branch. If it needs a decision " \
                                          "only the owner can make, run wf blocked with the question."
      if build.exit == :blocked
        reply = step :"question_#{n}", by: :owner, exits: [:continue, :stop],
                                       prompt: "dev asks:\n#{build.text.strip}\ncontinue: answer it (your text goes " \
                                               "to dev). stop: end the cycle."
        halt "the owner stopped the cycle at question_#{n}" if reply.exit == :stop
        next
      end
      review = step :"review_#{n}", by: :reviewer, exits: [:approve, :changes],
                                    prompt: "Review this iteration's change for correctness (#{request}). " \
                                            "Only this iteration: #{diff}."
      next if review.exit == :changes

      tests = step :"verify_#{n}", by: :tests, exits: [:done, :failed]
      next if tests.exit == :failed

      loop do
        shipped = step :"deliver_#{n}", by: :deliver, exits: [:done, :escalate, :failed]
        if shipped.exit == :done
          since = shipped.text[/ at (\h{7,})/, 1] || since
          break
        end
        again = step :"undelivered_#{n}", by: :owner, exits: [:retry, :stop],
                                          prompt: "#{shipped.text.strip}\nretry: you fixed it, deliver again. " \
                                                  "stop: end the cycle."
        halt "the owner stopped the cycle at undelivered_#{n}" if again.exit == :stop
      end
      break
    end
  end
end

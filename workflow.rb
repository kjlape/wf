# wf on wf (dogfooding). Each run gets its own worktree on branch wf/<run>.
#   wf run fix   "..."   delivers on a passing review plus passing tests.
#   wf run gated "..."   also waits for the owner to approve before delivering
#                        (answer with wf tui, or: wf answer approve|changes "<text>").
# bin/deliver refuses (and the run ends blocked, for the owner) when it cannot.
worktree
agent :dev,      launch: "claude"
agent :reviewer, launch: "claude"
script :tests,   run: "bin/test"
script :deliver, run: "bin/deliver"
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

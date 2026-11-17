# wf on wf (dogfooding). Each run gets its own worktree on branch wf/<run>.
# Delivery is automatic: a passing review plus passing tests fast-forward master.
# bin/deliver refuses (and the run ends blocked, for the owner) when it cannot.
worktree
agent :dev,      launch: "claude"
agent :reviewer, launch: "claude"
script :tests,   run: "bin/test"
script :deliver, run: "bin/deliver"

workflow :fix do
  loop do
    step :build, by: :dev, prompt: "Implement the request. Commit your work on the run's branch."
    review = step :review, by: :reviewer, prompt: "Review the change for correctness.",
                           exits: [:approve, :changes]
    next if review.exit == :changes
    tests = step :verify, by: :tests, exits: [:done, :failed]
    break if tests.exit == :done
  end
  step :deliver, by: :deliver
end

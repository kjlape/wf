# wf on wf (dogfooding). Each run gets its own worktree on branch wf/<run>.
# The owner answers the approve step with: wf answer approve|changes "<text>"
# (once: wf owner init).
worktree
agent :dev,      launch: "claude"
agent :reviewer, launch: "claude"
script :tests,   run: "bin/test"
human :owner

workflow :fix do
  loop do
    step :build,  by: :dev,      prompt: "Implement the request. Commit your work on the run's branch."
    step :verify, by: :tests
    step :review, by: :reviewer, prompt: "Review the change for correctness."
    ok = step :approve, by: :owner, prompt: "Merge it, or send it back with changes?", exits: [:approve, :changes]
    break if ok.exit == :approve
  end
end

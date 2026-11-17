# wf on wf (dogfooding). Each run gets its own worktree on branch wf/<run>.
worktree
agent :dev,      launch: "claude"
agent :reviewer, launch: "claude"
script :tests,   run: "bin/test"

workflow :fix do
  step :build,  by: :dev,      prompt: "Implement the request. Commit your work on the run's branch."
  step :verify, by: :tests
  step :review, by: :reviewer, prompt: "Review the change for correctness."
end

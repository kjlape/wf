agent :dev,      launch: "claude"
agent :reviewer, launch: "claude"
script :tests, run: "bin/test"

workflow :fix do
  step :build,  by: :dev,      prompt: "Implement the request."
  step :verify, by: :tests
  step :review, by: :reviewer, prompt: "Review the change for correctness."
end

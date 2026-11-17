agent :dev,      launch: "claude"
agent :reviewer, launch: "claude"

workflow :fix do
  step :build,  by: :dev,      prompt: "Implement the request."
  step :review, by: :reviewer, prompt: "Review the change for correctness."
end

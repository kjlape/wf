agent :dev,      launch: "claude"
agent :reviewer, launch: "claude"

workflow :fix do
  loop do
    step :build, by: :dev, prompt: "Implement the request."
    said = step :review, by: :reviewer, prompt: "Review the change.", exits: [:approve, :changes]
    break if said.exit == :approve
  end
end

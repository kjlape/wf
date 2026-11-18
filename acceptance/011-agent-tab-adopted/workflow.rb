agent :dev,      launch: "claude"
agent :reviewer, launch: "claude"
human :owner

workflow :fix do
  loop do
    step :build,  by: :dev,      prompt: "Implement the request."
    step :review, by: :reviewer, prompt: "Review the change for correctness."
    ok = step :approve, by: :owner, prompt: "Ship it, or send it back?", exits: [:approve, :changes]
    break if ok.exit == :approve
  end
end

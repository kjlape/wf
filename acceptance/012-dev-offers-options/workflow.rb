agent :dev, launch: "claude"
human :owner

workflow :fix do
  step :build, by: :dev, prompt: "Implement the request."
end

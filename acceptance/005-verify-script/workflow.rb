agent :dev, launch: "claude"
script :tests, run: "bin/test"

workflow :fix do
  step :build, by: :dev, prompt: "Implement the request."
  step :verify, by: :tests
end

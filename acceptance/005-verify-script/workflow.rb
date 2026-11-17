agent :dev, launch: "claude"

workflow :fix do
  step :build, by: :dev, prompt: "Implement the request."
  step :verify, by: :script, run: "bin/test"
end

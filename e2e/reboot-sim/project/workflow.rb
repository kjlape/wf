# The reboot simulation's project (rake e2e:reboot). Three small workflows,
# each a long step and then a marker, so a check can cut, stop or pause a run
# in its long step and see which step comes after:
#   turn    an agent turn that runs a slow shell command before wf done
#   script  a slow script step
#   owner   an owner step (wf answer owner done)
# The lengths are seconds in .e2e/think and .e2e/slow (the checks write them),
# so a check can make a step long enough to be cut and a rerun short.
wf_version "0.3.0"
# claude's launch flags are not restored by herdr after a reboot (SPIKES.md,
# "Reboot simulation"); its model and permissions are also in the container's
# ~/.claude/settings.json, so a restored claude needs no permission prompt.
agent :helper, launch: "claude --model haiku"
script :slow, run: "bin/slow"
script :mark, run: "bin/mark"
human :owner

workflow(:turn) do
  step :think, by: :helper, exits: [:done],
               prompt: "Run the shell command bin/think in the foreground (not in the background) and wait for " \
                       "it to finish; it takes a minute or so. Do nothing else. Then report done."
  step :mark, by: :mark
end

workflow(:script) do
  step :slow, by: :slow
  step :mark, by: :mark
end

workflow(:owner) do
  step :ask, by: :owner, exits: [:done], prompt: "Answer done."
  step :mark, by: :mark
end

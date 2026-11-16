# AT-1: hello-world

Breadcrumb for the adoption contract: a four-line workflow file runs one agent
step end to end. The agent is launched in its own tab, gets a rendered prompt
once idle, posts `wf done`, and the run ends `done`.

Also guards the hello-world budget: `workflow.rb` must stay at 4 non-blank,
non-comment lines. If that budget breaks, stop and talk to the owner.

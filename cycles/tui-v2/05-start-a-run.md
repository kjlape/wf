# 05: start a run

Status: not started.

## Goal

The owner starts a run from the TUI: picks a workflow, types the request, and the run starts in its own herdr tab, where it keeps running after the TUI quits (decision B1).

## Behavior

- **`n`** on the inbox or the runs list opens a start form, titled `new run`. Its exits picker lists the workflows `workflow.rb` defines, in file order (Tab and left/right pick, as for exits), and its text box is the request. ctrl-s starts the run. Esc cancels.
  - The workflows come from loading `workflow.rb` the way `wf run` does. An untrusted workflow refuses the form with `workflow.rb not trusted; t reviews` (04), and a load error is the form's message, verbatim.
  - An empty request is refused on the form (`the request is empty`), as `wf run` refuses one.
- **Starting it.** The TUI opens a tab in the repo's herdr workspace through the adapter's `launch`, labelled `wf run <workflow>`, with the TUI's working directory as its cwd, running `<CLI::BIN_DIR>/wf run <workflow> <request>`, with the request shell-quoted. The TUI does not wait for the run. The bottom line says `started wf run <workflow> in tab <tab id>`, and the run appears in the inbox and the runs list when the runner writes its first events.
  - When the tab's command exits, the tab stays open, so the owner can read why a run that never started was refused.
- **Without herdr** (the adapter cannot bind), the form's message is `herdr is not running; start it in a shell:` and the command, ready to paste. Nothing starts.
- **The help lines** include `n new run` on the inbox and the runs list.
- **README**: `n` and where the run's output is.

## Tests

- App: `n` opens the start form with the workflows as its choices. ctrl-s with a request asks for a start with the chosen workflow and the text, and with an empty request stays on the form with the message. Esc cancels.
- The loop, with the fake adapter: a start calls `launch` once with the label, cwd and quoted command, and the bottom line names the tab. A request with quotes and newlines survives quoting (run the quoted command through `/bin/sh -c` with a stub `wf` that echoes its argv). An adapter that cannot bind gives the shell command and launches nothing.
- Loading: an untrusted `workflow.rb` refuses the form, and a load error shows verbatim.
- AT-1 to AT-8 pass unchanged.

## Done when

A run started from the TUI runs to its end in its own herdr tab, with the TUI closed partway through, and `rake test` passes.

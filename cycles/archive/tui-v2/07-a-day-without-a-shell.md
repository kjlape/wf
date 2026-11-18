# 07: a day without a shell

Status: done (r-ed28). One shell: setting this Status: line, since the checkpoint's `again` needs it and the TUI cannot write it (r-2d68 asked checkpoint_7 to checkpoint_9); the fix is `tasks/04-checkpoint-done-exit.sh`.

## Goal

See the cycle work for real: the owner takes one change from start to cleaned without typing in a shell, and every place they had to leave the TUI on 2026-11-18 now has a key.

## The run

Open `wf tui` in a herdr tab, then do everything below from it. The request asks dev a question, so the reply path is part of the check:

```sh
wf tui
# n, pick fix, and type:
#   Add one line to the end of DECISIONS.md naming the TUI key the owner used most during cycle tui-v2 07. You do not know; use wf ask to ask the owner. Change nothing else.
```

## What to check

- `n` starts the run in its own tab, and the run appears in the inbox.
- dev's question raises a herdr notification while the owner is in another tab. Enter on it replies, and `g` on the run view shows dev's tab.
- The run delivers. If it touches the gate, `ctrl-o` reads the whole diff before `merge`.
- After delivery, if `lib/` changed, the top line says the TUI is out of date and `R` restarts it. If `workflow.rb` changed, `t` reviews and trusts it.
- `c` on the runs list cleans the run.
- If anything blocks, Enter reads why and `d` dismisses it.
- At no point did the owner type in a shell. Note every time they had to.

## Done when

Every check above held. Write `Status: done (<run>).`, with a one-line note of each time the owner still needed a shell, as the next fixes.

Owner:

# 03: a real question, answered

Status: done (r-57ce), delivered at 72c7625. Surprise: the first try (r-152d) asked and got the answer fine, but dev ran wf blocked on a GPG signing timeout; fixed by 0555d56 (the prompt says to wf ask about what the owner can fix) and ee387f4 (a blocked build or review in fix and gated asks the owner).

## Goal

See the cycle work for real: a `wf run fix` in herdr, whose dev (Claude) asks the owner with `wf ask`, waits idle, gets the owner's answer typed into its tab, and finishes the step, and the run delivers.

## The run

A trivial change that cannot be done without the owner's choice. Start it from the main checkout, with `wf tui` open in another tab (started after 02 is delivered, so it runs the new code):

```sh
exe/wf run fix "Add one line to the end of DECISIONS.md recording which of two words the owner prefers for a question an agent asks mid-turn: 'question' or 'ask'. You do not know; use wf ask to ask the owner, then write the line with their answer. Change nothing else."
```

## What to check

- dev runs `wf ask` and goes idle. The runner prints `wf: dev asks: ...` and does not remind dev.
- The TUI shows an `asked` entry for the run. Enter opens the reply form with the question and no exits; reply and Ctrl-S.
- The runner prints `wf: answer delivered to dev`, and the answer appears in dev's Claude tab as a new message (`herdr agent prompt`, or send-text and Enter when herdr refuses it).
- dev writes the line with the owner's word, runs `wf done`, and the run goes through review, verify and deliver.
- `wf show <run>` lists `question.asked`, `question.answered` and `question.delivered` in order, and the run has no anomaly.
- `wf inbox` says `nothing needs you`, and `wf clean` cleans the run.

## Done when

Every check above held. Write `Status: done (<run>).`, with a one-line note of anything that surprised you (for example Claude not stopping after `wf ask`, or the answer typed while Claude was still busy).

Owner:

# 13: a real question through GitHub and Fizzy

Status: passed, 2026-12-11, on the owner's machine, with an isolated config, state and daemon rather than the installed one. Runs: r-0217 (steps 1 to 4, a pick on GitHub), r-ea8a (step 4, a pick with its note), r-6b8b (step 5), r-c228 (step 6), r-76ab (steps 7 and 8; the 👍 off the whitelist came from a second Fizzy account), r-4143 (step 9, the logged-out `fizzy` simulated for the test daemon alone). The first smoke run found three adapter bugs, fixed in 05e127f and c14a249.

- **Depends on:** 01 to 12. **Lane:** owner.
- **Size:** owner (no code). **Axis:** real use.
- **Files:** this file only (the result and the run ids go in its Status line).

**Job:** When the owner is away from the machine running wf, a real agent's question reaches them on GitHub and on Fizzy, and their answer from a phone carries the run on, observed via the run's log (`via` on `question.answered`) and the remote items closed with their outcome.

## Steps

1. Configure `[hooks.github]` (a private inbox repository in `[hooks.github.repos]`) and `[hooks.fizzy]` (a board, optionally a column), each whitelisting the owner's own account. `wf hooks` shows both resolved.
2. `wf daemon restart`. `wf daemon status` shows `hooks     github ok, fizzy ok` after the first pass.
3. Start a real run whose agent asks a question with options. Within a minute, an issue and a card appear with one comment per option.
4. From a phone, comment on the GitHub issue, then 👍 an option. The agent receives the pick with the comment as its note; `wf show <run>` reads `via github (<login>)`; the issue and the card both close with their outcomes (the card as `Answered via github …`).
5. A second question: on Fizzy, comment and 👍 your own comment. The agent is told none of its options were picked. (A bare comment alone first: nothing is recorded.)
6. A third question: answer it in the TUI first. Both remote items close with `Answered in wf`.
7. Have someone not on the whitelist (or a second account) 👍 an option: nothing is recorded, the TUI shows the ignored notice, `wf hooks` lists it.
8. A fourth question: pause the run (`wf daemon stop`), 👍 an option, check `wf hooks` shows it held and the item stays open, then resume: the answer is recorded and delivered.
9. Break one hook (`fizzy` logged out): the TUI header says it is failing, the daemon log backs off, logging back in recovers it.

## Done when

Steps 1 to 9 pass on the owner's machine, with the run ids recorded here.

## Deployment

Not applicable.

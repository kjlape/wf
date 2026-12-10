# 13: a real question through GitHub and Fizzy

Status: not started; the owner's.

- **Depends on:** 01 to 12. **Lane:** owner.
- **Size:** owner (no code). **Axis:** real use.
- **Files:** this file only (the result and the run ids go in its Status line).

**Job:** When the owner is away from the machine running wf, a real agent's question reaches them on GitHub and on Fizzy, and their answer from a phone carries the run on, observed via the run's log (`via` on `question.answered`) and the remote items closed with their outcome.

## Steps

1. Configure `[hooks.github]` (a private inbox repository in `[hooks.github.repos]`) and `[hooks.fizzy]` (a board, optionally a column), each whitelisting the owner's own account. `wf hooks` shows both resolved.
2. `wf daemon restart`. `wf daemon status` shows `hooks     github ok, fizzy ok` after the first pass.
3. Start a real run whose agent asks a question with options. Within a minute, an issue and a card appear with one comment per option.
4. From a phone, 👍 an option on GitHub and add a comment. The agent receives the pick with the note; `wf show <run>` reads `via github (<login>)`; the issue and the card both close with their outcomes (the card as `Answered via github …`).
5. A second question: answer it on Fizzy with a comment only. The agent is told none of its options were picked.
6. A third question: answer it in the TUI first. Both remote items close with `Answered in wf`.
7. Have someone not on the whitelist (or a second account) 👍 an option: nothing is recorded, the TUI shows the ignored notice, `wf hooks` lists it.
8. Break one hook (`fizzy` logged out): the TUI header says it is failing, the daemon log backs off, logging back in recovers it.

## Done when

Steps 1 to 8 pass on the owner's machine, with the run ids recorded here.

## Deployment

Not applicable.

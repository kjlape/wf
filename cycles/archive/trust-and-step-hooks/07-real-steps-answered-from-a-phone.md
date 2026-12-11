# 07: real steps answered from a phone (release checkpoint)

Status: passed, 2026-12-11, on the owner's machine with an isolated wf, against a private test repository and a test board. Runs: r-7cd5 (steps 2 to 5: changes with a note on GitHub, a late 👍 on the old issue ignored, approve on Fizzy), r-c244 (step 6, answered in the TUI), r-e0e4 (step 7, held while paused, delivered on resume). A second, independent review then found that a step's posts could be edited to swap its exits; fixed before release, as were the whitelist reread and its ASCII fold.

- **Depends on:** 01 to 06. **Lane:** owner.
- **Size:** owner (no code). **Axis:** real use.
- **Files:** this file only (the result and the run ids go in its Status line).

**Job:** When the owner is away from the machine, a real run's approve step reaches them on GitHub and on Fizzy, and their 👍 from a phone carries it on, observed via the run's log.

## Before the owner's try (the builder)

`rake test` passes on `remote-owner`; `rake smoke:hooks` passes on both services; README and PROTOCOL.md read right; nothing of trust is on the branch (`sends = ["trust"]` is refused).

## Steps (the owner)

1. Add `sends = ["questions", "steps"]` to the GitHub and Fizzy hooks; `wf daemon restart`; `wf hooks` shows both ok.
2. Start a run with an owner step (`wf run gated` on wf itself will do). Within a minute, an issue and a card show the question, the request, the latest report and the exits. They read well on a phone.
3. Comment, then 👍 `changes`. The builder's next turn gets the comment; both items close, the other service's without your name.
4. At its next visit to the step there's a new issue and card. 👍 `changes` on the **old** issue: nothing happens.
5. 👍 `approve` on the new one. The run delivers; `wf show` says `via github (<login>)`.
6. Another run: answer its step in the TUI. Both items close with `Answered in wf.`
7. Another: `wf daemon stop`, 👍 an exit, `wf hooks` says 1 held; start the daemon and `wf daemon resume`: it's recorded.

## Done when

Steps 1 to 7 pass, with the run ids here. **Then offer the owner release 0.9.0** (steps): merge `remote-owner` to master, and bump. Trust slices don't merge into `remote-owner` before this.

## Deployment

A minor release: new config, new hook traffic, an additive event field. No `skill/wf-migrate` page: workflows don't change. Rolling back: take `steps` out of `sends`.

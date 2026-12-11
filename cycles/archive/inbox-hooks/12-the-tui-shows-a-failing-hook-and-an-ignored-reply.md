# 12: the TUI shows a failing hook and an ignored reply

Status: done (2026-12-10). `rake`: 1395 runs, 0 failures. Choices made while building are under "Decisions (made while building)" below; the three strings approved by the owner.

- **Depends on:** 02 (state fields). **Merges after:** 03 (which writes `ignored`; this slice tests against written state files). **Parallel with:** 03, 05, 07, 09, 10, 11 (wave 2). **Lane:** F.
- **Size:** S, est ~75 LOC (bottom-up ~50 × 1.5: reading the states into `App::Machine` ~15, the header note ~10, the ignored notice ~25; analogue: daemon 13's stop notes in the header). **Axis:** entry method (the TUI).
- **Files:** `lib/wf/cli.rb` (`tui_machine`), `lib/wf/tui/app.rb` (`App::Machine` gains `hooks_failing`, `ignored`; the notice on a new ignored entry), `lib/wf/tui/frame.rb` (`header`), README (the TUI paragraph). Tests: `test/tui_*_test.rb` (the header and notice tests beside the existing machine-note tests).

**Job:** When a hook starts failing, or someone not on the whitelist answers a question, the owner sees it in the TUI they already have open, observed via the header note `hook fizzy failing` and the notice `ignored: mallory on r-3f2a (not on the whitelist)`.

## Goal

Pitch decision 15's TUI half.

## Behavior

- **`tui_machine`** (`lib/wf/cli.rb:564`) also reads every configured hook's state (cheap: small JSON files) into `App::Machine`: `hooks_failing` (names) and `ignored` (the newest entries' `{key, author, why, at}`). A config error leaves both empty; the TUI never fails on hooks.
- **Header:** while any hook fails, a note `hook fizzy failing: wf hooks` (several: `2 hooks failing: wf hooks`) among the existing notes (`frame.rb:141`), cut the same way on narrow screens.
- **Notice:** an ignored entry newer than the last one seen while the TUI is open shows once as the TUI's notice line, `ignored: mallory on r-3f2a (not on the whitelist)`; entries already there when the TUI starts are not shown again.
- A hook whose state has only `not_forwarded` entries (a question the adapter refused, 02b) is not failing: no header note. `hooks_failing` is the hooks whose state has an `error`.
- Nothing about hooks is shown when none are configured.

## Tests

The header with one and with two failing hooks, and narrow; the notice once for a new ignored entry and not again on the next poll; no hooks, no notes; a state file that can't be read shows nothing.

## Done when

A TUI test whose poll returns a machine with `hooks_failing: ["fizzy"]` shows `hook fizzy failing: wf hooks` in the header, a new ignored entry shows its notice once, and `rake test` passes.

## Decisions (made while building)

- **The note's place:** after the daemon's version note, before `workflow.rb not trusted`.
- **Several new ignored replies** show in turn, oldest first: one is the notice until a key or tap clears it, and the next poll shows the next. A reply also waits while another notice, an error, a resume question or a form is up, so it neither overwrites one nor is lost behind it.
- **The run in the notice** is as the TUI inbox names it (owner): `r-3f2a` for the current project's, `r-3f2a@beta` for another's; `wf hooks` shows `<run>@<project>`.
- **A config error** leaves `ignored` nil (unknown) rather than empty, so replies from before the TUI started are not shown as new once the config is fixed. Whatever is wrong with a state file reads as an empty state.

## Deployment

Not applicable: a local change.

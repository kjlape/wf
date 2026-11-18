# 08: end to end, and the MVP is complete

Status: done (r-3439).

## Goal

One test drives the real TUI against a real run (the fake adapter and the fake clock) through AT-7's bounce and approval, with scripted keys. Then close the cycle.

## Behavior and test

- Start AT-7's workflow with the AT harness, without the scripted owner (the `owner:` entries), so the run waits at `approve`.
- Drive `wf tui`'s real loop (`Input` over a pipe of escape bytes, `App`, `Frame`, and `Painter` writing to a `StringIO`) with scripted keys and the fake clock. After each step, assert on `Frame.build`'s lines: tty-\* has no screen to read back, so the frame is the screen under test. Expect the waiting entry, open it, pick `changes`, type `Rename copyBtn to copyButton.`, and submit. The run bounces to build.
- Then expect the second waiting entry, answer `approve`, and the run ends `done`.
- Assert the run's normalized events equal AT-7's `expected_events.yml`. The owner events came from the TUI, signed with the test key, and nothing else differs.
- Do not edit AT-7. If the stream differs, stop and run `wf blocked` with the difference.

## Closing the cycle

- **README:** a `wf tui` section (start it, answer, the run view, the keys), and `wf inbox` / `wf show`.
- **DECISIONS:** a section for the cycle that points to the iteration files.
- **This cycle's overview:** set `Status: complete` and list anything dogfooding showed that the MVP lacks, as candidates for the next cycle.

## Done when

The end-to-end test passes, `rake test` passes, and the overview is marked complete.

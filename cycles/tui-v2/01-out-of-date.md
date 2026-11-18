# 01: out of date

Status: not started.

## Goal

A TUI running older code than the code on disk says so, and the owner restarts it in place with one key. Every later iteration of this cycle leaves the owner's TUI out of date, so this one comes first.

## Behavior

- **What changed.** At start, `Tui.start` records a code stamp: the newest modification time of the files under `lib/` and of `exe/wf`, found from `CLI::BIN_DIR`, not the cwd. Each poll compares a fresh stamp, and `App::Poll` carries `outdated: true` once any file is newer. A poll that fails keeps the last value.
- **What the owner sees.** While `outdated`, the top line ends with `wf changed on disk; R restarts` in place of `live <n>`, which moves after it when there is room. Nothing else changes: the inbox, answering and the other modes keep working on the old code.
- **`R`** (capital, so it is not typed by accident), anywhere but the answer form and only while `outdated`: the loop closes the painter (leaving the alternate screen, cursor shown), leaves raw mode, and `exec`s the same `wf tui` command line with the same environment. Before `outdated`, `R` does nothing. In the form, `R` is text.
- **README**: the top line's new message and `R`.

## Tests

- App: `R` does nothing before `outdated` and asks for a restart after (`restart?`), and in the form it is text. A poll with `outdated: true` sets it, and a failed poll keeps it.
- Frame: the top line with `outdated`, alone and with `live 2`, at 80 and at 40 columns.
- The loop, with a fake stamp and an injected `exec`: a stamp that changes between two polls sets `outdated`; `R` closes the painter before calling the injected `exec` with the original argv and env.
- The stamp: a temp tree where touching a file under `lib/` changes it, and a file outside `lib/` does not.
- AT-1 to AT-8 pass unchanged.

## Done when

A TUI left open across a delivery says it is out of date, `R` brings it up on the new code in the same tab, and `rake test` passes.

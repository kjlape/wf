# Iteration 6: the MVP TUI

Status: proposed, not started. Written 2026-11-17 alongside the rewrite of iteration 5. It depends on iteration 5 (human steps, owner signing, `wf answer`).

## Goal

`wf tui` is where the owner works with wf. It identifies the owner by the iteration 5 key, shows what is waiting for them, and turns their actions into signed owner events. From here on, wf is built mostly by iterating on this TUI against real dogfood runs.

The log is the only interface between the TUI and the runner. The TUI reads the store, and it writes only through the same owner write path that `wf answer` uses. It never talks to the runner process directly. So the TUI, the runner, and later a native app can each change on their own.

## MVP scope

1. **Identity.** On start, load the owner key and show its `key_id`. Refuse to start without one, and tell the owner to run `wf owner init`. For each run, show whether its bound owner key (`principal.bound`) matches. A run bound to another key is read-only.
2. **Waiting for you.** A list of open human steps across the runs in this state directory: the run, the step, the question (the open turn's prompt), the offered exits, and how long the step has been waiting. This is the main screen.
3. **Answer.** Pick a step, pick an exit, and type text, which may be multi-line. This produces a signed `step.reported`, through the same path as `wf answer`. The TUI shows the write path's error text for a rejected answer, unchanged.
4. **Run view.** The selected run's projection (state, step, sessions, anomalies) and its event tail. Blob text (results and prompts) opens on demand.
5. **Live updates.** Poll the store, as the runner does, at about 1 s, with no subscription. A new waiting step shows up without a restart.

Not in the MVP: starting runs from the TUI, controlling herdr tabs, notifications, more than one human, editing workflows, and remote state directories.

## Decisions for the owner

### A. Which gem? (blocking)

The owner chose a TUI gem over stdlib-only. Candidates for a short spike, each scored on the five MVP features above:

- **The tty-\* family (pure Ruby):** `tty-reader`, `tty-cursor`, `tty-screen`, `tty-box`, `pastel`, and `tty-prompt` for the answer form. No C extensions. These are building blocks rather than a framework, so the update loop and layout are ours to write.
- **`curses`:** a C extension. It is a mature screen model, but low-level, and it adds a native build.
- **An Elm-style or immediate-mode Ruby TUI framework,** if a maintained one exists. The spike checks what is currently published and maintained before betting on one.

Recommendation: spend half a day on the spike and record it in SPIKES. Pick the option that makes the "waiting for you" screen plus the answer form the least code, and add it with a one-line justification in DECISIONS. Whichever gem wins, keep it in the TUI layer. Store, projection and signature-reading code stay dependency-free, so a native app can embed them.

Owner:

### B. Where the TUI runs (non-blocking)

Recommendation: `wf tui` is a plain command you run in any terminal, such as a herdr tab of its own. Later, `wf run` could open it, or herdr could pin it next to the workspace. Nothing in the MVP depends on where it runs.

Owner:

### C. One state directory or many (non-blocking)

Each repo has its own `.wf/` (brief §5.4 #2), so dogfooding wf and working on a client repo means two state directories. Recommendation: the MVP reads the directory it was started in, or `WF_STATE_DIR`. A user-level list of known state directories comes after the MVP, as soon as dogfooding shows it's needed.

Owner:

## The AT

The TUI is a thin client, so it is tested in layers:

- **A view model, without a terminal.** A pure function from the store (events, blobs, verified set) to what the screens show: the waiting list, the run view, the offered exits. It gets unit tests with hand-written logs, and it reuses AT-7's log as a fixture.
- **The answer action.** Through the view model's command, it produces the same signed event as `wf answer`. One test checks that the bytes match.
- **One end-to-end test.** Start AT-7's workflow with the fake adapter. Drive the TUI's input with scripted keystrokes against a fake terminal (or a pty, depending on the gem), answer `changes` and then `approve`, and expect AT-7's event stream.

## Work order

1. The gem spike (decision A). Record it in SPIKES and DECISIONS.
2. The view model and its unit tests.
3. The waiting list, the answer form, and the run view, on the chosen gem.
4. The end-to-end test against AT-7.
5. Dogfood. Answer real wf-on-wf runs from the TUI, and file what hurts as the next iteration's list.
6. Update README, DECISIONS and LEAKS. Stop and report.

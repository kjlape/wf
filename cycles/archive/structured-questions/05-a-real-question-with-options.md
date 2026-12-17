# 05: a real question with options

Status: done (2026-12-17). The owner closed the cycle on 2026-12-10 without the real-run check, releasing on 01 to 04 and the full suite; the owner approved it on 2026-12-17, having used the feature successfully on real runs for days (real agents offering options, picked in the TUI). No run ids are recorded.

- **Depends on:** 02, 03, 04. **Parallel with:** none.
- **Size:** owner. **Files:** this file only (the result goes in its Status line, and in ROADMAP's Done row at close-out).

**Job:** When the cycle's code is installed, the owner sees a real agent in a real run offer options, picks one from the TUI (on a phone over SSH if at hand), and sees the agent act on the pick; and once answers outside the options and sees the agent reconsider, observed via the run's log (`question.asked` with options, `question.answered` with and without a pick, `question.delivered`) and `wf show`'s `picked:`.

## Goal

A dogfood check, as `cycles/archive/ask-the-owner/03-a-real-question.md` was: the pitch's whole loop with a real agent, not the fake adapter. Not a code change.

## The run

1. Install the branch's wf (`bin/install`), and in herdr start a small `wf run fix` whose request invites a choice, for example: `Rename the helper in <file>; ask me which name to use, offering two.`
2. When the TUI's inbox shows `asked` with numbered options, open it: the first option is picked; add a note or not, Ctrl-S.
3. Check the agent's next message in its tab names the pick (and note), and that the run delivers with `wf show` saying `picked: <label>`.
4. In a second run (or a later question), pick **other** and type a different framing. Check the agent says it is reconsidering, and asks again or carries on accordingly.
5. Record both run ids and anything that read badly (wording, layout on a narrow screen) in this file's Status line; file fixes as follow-ups.

## Done when

Both answers reached a real agent and both runs ended as the owner intended; the Status line names the runs.

## Deployment

Not applicable: an owner check.

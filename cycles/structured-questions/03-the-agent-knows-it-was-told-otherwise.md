# 03: the agent knows it was told otherwise

Status: not started.

- **Depends on:** 02 (`Render.answer` gets the options and the pick there). **Parallel with:** 04 (they share only README).
- **Size:** S, est ~40 LOC (bottom-up ~25 × 1.5; analogue 4fd2624, a `Render` text change, 4, plus the new branch of `answer`). **Axis:** business rule (an answer outside the options).
- **Files:** `lib/wf/render.rb` (`answer`, `ASK_LINE`), README (the `wf ask` paragraph), `skill/wf-onboard/SKILL.md` (the sentence on `wf ask`, line 84).
- **Decided before this slice starts** (see the overview's pending owner decisions): the text the agent receives for an answer outside the options; the turn prompt's wording for offering options.

**Job:** When the owner answers an agent's question with options by a plain `wf reply` instead of a pick, the agent is told plainly that none of its options was chosen and to reconsider its framing before carrying on, and agents are told to offer options in the first place, observed via the text typed into the agent's tab and the turn prompt (`prompt_includes`).

## Goal

The pitch's third section, "Other", and the turn prompt's guidance from its first. Without this slice an agent can't tell "do B" from "you're asking the wrong question"; with it, it can.

## Behavior

- **`Render.answer`** for a question with options and no pick: the decided text, which says the owner chose none of the offered options, gives the owner's text, and tells the agent to reconsider its framing before carrying on, asking again with `wf ask` if it needs to. The finish lines and `ask_line` follow as today.
- A question without options is delivered exactly as today; a pick as 02 made it.
- **`Render::ASK_LINE`** (the turn prompt, and the end of every delivered answer) gains the decided guidance: offer options with `--option` when the answer is a choice, put the recommended one first and say so in its description, and know that the owner can always answer outside them. `ask_line(wf)` keeps substituting the agent's `wf` command (as 4fd2624 made it), for `--option` too if the wording names the command.
- **Docs:** README's `wf ask` paragraph says what the agent receives for a pick and for an answer outside the options; the onboarding skill's `wf ask` sentence mentions `--option`.

## Tests

- `test/render_ask_test.rb`: the "other" text for a plain reply to a question with options; today's text, byte for byte, for a question without options; `ASK_LINE` includes the guidance; `ask_line` with an adopted agent's spelled command.
- `test/ask_runner_test.rb`: with the fake adapter, ask with options, the owner replies plainly, the text typed into the tab is the "other" text.
- AT-1 to AT-12 pass (`prompt_includes` checks are unaffected by a longer `ASK_LINE`); `rake test` passes.

## Done when

With the fake adapter, a plain `wf reply "Neither: this file is generated"` to a question offering Spaces and Tabs types the decided "none of your options" text with the owner's words into the agent's tab; every turn prompt with an owner tells the agent to offer options; `rake test` passes.

## Deployment

Not applicable: prompt text only. A run already in a turn when wf is upgraded keeps the prompt it was sent; its next delivered answer uses the new text.

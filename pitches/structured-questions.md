---
status: complete
pitched: 2026-12-05
started: 2026-12-07
completed: 2026-12-10
audited: ~
slices: cycles/archive/structured-questions/
---

# Structured questions: agents offer options, the owner picks or says otherwise

An agent that asks the owner something usually already knows the likely answers. It should offer them as choices the owner can pick from with one key, and the owner should always be able to step outside them when the agent has the question wrong.

## Problem

**Every answer is typed from scratch.** `wf ask` takes free text and `wf reply` gives free text back. Most questions agents ask are choices: tabs or spaces, keep the old name or rename, fix it here or file it for later. The agent often lists the choices in its prose ("should I A, or B?"), and the owner then retypes one of them, often from a phone over SSH, where typing is the slow part. A question that should take one keypress takes a sentence.

**The agent's options can't be seen at a glance.** In the inbox and the TUI the options are buried in the question's text. The owner has to read the whole question to see what's being offered and whether there's a recommended choice.

**"None of these" has no shape.** When the agent has misread the situation, the right answer is to reject its framing and say what's actually going on. Today that answer looks like any other reply. The agent can't easily tell "do B" from "you're asking the wrong question", so it may pick the closest option and carry on.

## Appetite

One small cycle. The scope is limited to the existing ask/reply flow: `wf ask`, `wf reply`, the inbox, the TUI reply form, `wf show`, and what the agent is told and receives. Owner steps, exits and workflows don't change.

## Solution

### The agent offers options

`wf ask` takes repeated `--option` flags. Text before the first `: ` is the option's label, and the rest is an optional description:

```sh
wf ask "Tabs or spaces for the config file?" \
  --option "Spaces: matches the rest of the repo" \
  --option "Tabs: matches .editorconfig"
```

Options are optional, so a plain `wf ask "<question>"` works as it does today. An ask is refused, with nothing recorded, when it has a single option, more than a handful of options, duplicate labels, an empty label, or a label named `other`, which is reserved.

The turn prompt tells agents to:
- offer options when the answer is a choice;
- put the recommended option first and say so in its description;
- remember that the owner can always answer outside the options.

It's still one open question per run, and single choice only.

### The owner picks or says otherwise

The inbox and `wf show` list the options under the question, numbered:

```
asked    r-3f2a  build  dev (4m)  Tabs or spaces for the config file?
           1. Spaces — matches the rest of the repo
           2. Tabs — matches .editorconfig
```

From the CLI:

```
wf reply --pick 1                        # Spaces
wf reply --pick Tabs "and fix .editorconfig to match"
wf reply "Neither: this file is generated, edit the template instead"
```

`--pick` takes a number or a label (case-insensitive). The text after it is an optional note. A plain `wf reply <text>`, without `--pick`, is an answer outside the options. On a question without options, `--pick` is refused, and plain `wf reply` works as it does today.

In the TUI, the reply form for a question with options shows the same option picker the answer form uses for exits, with **other** fixed as the last choice:

```
reply  r-3f2a  build  dev
Tabs or spaces for the config file?
  Spaces — matches the rest of the repo
  Tabs — matches .editorconfig

[Spaces]  Tabs   other

note (optional)_
```

With an option picked, the text field is an optional note. With **other** picked, the field is required and its label says so ("your answer"). Submitting **other** with an empty field is refused in the form, as an empty reply is today.

### The agent knows which kind of answer it got

The agent's next message makes the kind of answer unmistakable:

- **A pick:** it names the chosen option and adds the note, if there is one.
- **Other:** it says plainly that the owner chose none of the offered options, gives the owner's text, and tells the agent to reconsider its framing before carrying on, asking again if it needs to.

The run log records which option was picked, so `wf show` and the run view display "picked: Spaces" (or "other") next to the answer.

## Rabbit Holes

- **Several questions in one ask.** Claude's own question tool batches up to four, and it's tempting to match it. That breaks the one-open-question rule, and the reply CLI, the form and delivery would all need per-question parts. An agent with two questions asks, waits, and asks again.
- **Multi-select.** It would turn the picker into toggles and make "picked" a list everywhere. "other" plus a note covers combinations ("both: tabs in Makefiles, spaces elsewhere").
- **Parsing options out of the question text.** A bulleted list at the end of a question looks like options, but treating it as options turns ordinary prose into choices by accident. Options exist only when the agent passes them explicitly.
- **Reusing exits for options.** The form's picker is shared, but an option isn't an exit. Picking one doesn't end the step or route the workflow. Keep options in the question, not the step.

## No Gos

- Does not let scripts or owner steps ask structured questions. It's agents only, as with `wf ask` today.
- Does not support more than one open question per run, or multi-select.
- Does not change owner steps, `wf answer`, or how exits are chosen.
- Does not remember or suggest answers from earlier runs.
- Does not change how old runs' questions display or replay. A question without options looks as it does today.

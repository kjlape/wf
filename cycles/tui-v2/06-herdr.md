# 06: herdr

Status: not started.

## Goal

The owner does not have to watch the TUI to know something needs them, and can jump from a run to its agent's tab. Both through herdr, which already runs every agent.

## Behavior

- **Notifications** (decision E). When a poll's inbox has a `waiting`, `asked` or `blocked` entry that the previous poll did not have, the TUI calls `herdr notification show "wf: <run> <kind>" --body "<step>: <first line of its question or text>" --sound request`, once per entry. An entry is the run plus its kind plus its step, so a run asked again in a later step notifies again. The entries already there on the first poll do not notify. A failed notification is ignored, and the TUI goes on.
  - The adapter gains a `notify(title:, body:)` behind a `:notify` capability (the adapter contract already names it as optional). The fake adapter records calls. Without the capability, there are no notifications.
- **`g` on the run view** focuses the tab of the selected step's agent (its session from the run's `session.opened`), through the adapter's new `focus(tab_id)` (`herdr tab focus <tab_id>`). A human or script step, or a session whose tab is gone (`tab_exists?` false), gives a notice (`no tab for <step>`, or `<role>'s tab is closed`).
- **Help lines**: `g tab` on the run view.
- **README**: notifications, and `g`.

## Tests

- The loop, with the fake adapter: a new waiting entry notifies once and the next poll with the same entry does not; the first poll's entries do not notify; a new step of the same run notifies again; a notify error does not stop the loop; an adapter without `:notify` is never called.
- App: `g` on an agent step asks to focus its tab; on a human step it gives the notice.
- The herdr adapter, with a stub shell: `notify` and `focus` run the right `herdr` commands.
- AT-1 to AT-8 pass unchanged.

## Done when

A question from an agent pops a herdr notification while the owner is in another tab, `g` takes them to that agent, and `rake test` passes.

---
status: pitched
pitched: 2026-12-10
started: ~
completed: ~
audited: ~
slices: ~
---

# Inbox hooks: agents' questions go out, the owner's answers come back

An agent's question should reach the owner wherever the owner already works, such as a GitHub issue, a Fizzy card or a private decision-card app, and the answer given there should come back to the agent as if the owner had typed `wf reply`. wf only has to speak one small protocol. Each service gets its own adapter, a separate program anyone can write.

## Problem

**A question waits until the owner looks at wf.** `wf ask` puts a question in the inbox, and the agent's step waits on it. The owner only sees it in `wf inbox`, in `wf tui`, or in a herdr notification on the machine running wf. Away from that machine, the owner has to SSH in and open the TUI. Most questions take seconds to answer, but they sit for hours because nobody saw them.

**The owner already has places where decisions get made.** Issues, a kanban board, or a private decision-card app built for answering one question at a time from a phone. wf can't put a question in any of them, and an answer given there can't reach the agent. The owner ends up copying the question out and typing the answer back in by hand.

**There's no way to add a service without changing wf.** The only outbound channel is the herdr notification, which is built into wf. Every new destination would mean new code in wf's core, plus a release, and a private destination can't ship in a public repo at all.

**Remote answers on the roadmap are a long way off.** Peer to peer (Next #10, stage b: remote answers) needs signed runner events, principals and a sidecar first. Meanwhile, a polled issue tracker is enough to answer a question from a phone today.

## Appetite

One cycle (M), a proposal for the owner to confirm (see the open questions). The scope is forwarding open `asked` inbox entries to services and bringing their answers back, by polling, through adapters wf calls, with a GitHub Issues adapter and a Fizzy adapter to prove it. Owner steps, push delivery and everything else in the inbox stay as they are.

## Where this sits on the roadmap

- **Not Next #10 (peer to peer).** That's the owner signing from any device, with a runner that orders answers from peers. Here the owner's own machine signs on the owner's behalf, after checking that the remote answer came from an identity on the allowlist. It's a bridge until #10 exists, and it shouldn't be designed as its transport.
- **Not Next #5 (plugins).** Plugins are blocks workflows are built from. Adapters sit outside any workflow: they see the owner's inbox, not a run's steps.
- **Room for Next #6 (intake).** An adapter that can read a service could one day propose work items from it. That's out of scope here (see No Gos), but the protocol shouldn't make it impossible.
- **Room for push.** A webhook relay for non-public services is planned as a separate project. Its job will be to tell wf "something changed, look now" instead of wf asking every so often. This pitch builds only polling, but the protocol should let an answer arrive by either route without changing the adapters.

## Solution

### Decided by the owner

1. **Adapters are executables that speak JSON over stdin and stdout.** Any language works. wf calls an adapter to forward a question, to poll for answers, and for whatever else the protocol needs. The GitHub and Fizzy adapters are small scripts wrapping the `gh` and `fizzy` CLIs. wf's core learns the protocol and nothing about any particular service.
2. **Trust is a per-adapter allowlist.** Each hook's config names the remote identities whose answers count, such as a GitHub login or a Fizzy user. An answer from anyone else is ignored and noted. An accepted answer is recorded exactly as `wf reply` records one: signed locally with the owner key, through the same path, so the run sees an ordinary owner answer. Unsigned answers are ignored, as they are today.
3. **Questions only, at first.** Hooks forward `asked` entries (an agent's `wf ask`) and bring back their answers, including a pick of one of the question's options. `waiting` (owner steps), `blocked`, `stale` and `paused` entries stay local.
4. **Pitch first, then a cycle of slices.**

### What the owner sees

The owner configures a hook once:

```toml
# Illustrative only: the shape of this section is open question 2.
[hooks.github]
adapter = "wf-hook-github"
repo = "example/inbox"
allow = ["octocat"]

[hooks.fizzy]
adapter = "wf-hook-fizzy"
board = "Agent questions"
allow = ["owner@example.com"]
```

When an agent asks a question, it appears in each configured service shortly after it appears in `wf inbox`. It shows the question, the run, the step, the role and the numbered options. The remote item also says how to answer: pick an option, or answer outside them.

```
Tabs or spaces for the config file?

run r-3f2a · build · dev
  1. Spaces — matches the rest of the repo (recommended)
  2. Tabs — matches .editorconfig

Answer with an option's number, or write your own answer.
```

The owner answers there. On the next poll, wf records the answer, the agent receives it as it would a `wf reply` (a pick with an optional note, or an answer outside the options with the instruction to reconsider), and the remote item is marked answered.

```
$ wf show r-3f2a
...
asked    build  dev  Tabs or spaces for the config file?
answered picked: Spaces   via github (octocat)
```

An answer from someone who isn't on the allowlist does nothing to the run. wf notes it where the owner will see it (open question 8), and the remote item stays open.

A question answered in the TUI or with `wf reply` first is closed out on the remote side too. So is a question whose step ends before anyone answers. Exactly what that looks like is open question 6.

A command lists the hooks and their health:

```
$ wf hooks
github  wf-hook-github  ok      2 open, last poll 12s ago
fizzy   wf-hook-fizzy   failing since 10:42: fizzy: not authenticated
```

## Rabbit Holes

- **Building push now.** Webhooks need a public endpoint, and wf and its agents run on machines that aren't public. That's the job of the planned relay project. Here, only keep the protocol free of anything that assumes polling, such as an adapter that must be asked before an answer can arrive. Don't build a listener.
- **A plugin system inside wf.** Loading adapters as Ruby, a gem registry, or adapter discovery beyond "a program wf can run" would grow the core this design keeps small. An adapter is an executable and a config entry.
- **Making the remote service the source of truth.** It's tempting to sync state both ways, with edits, reopens and labels flowing back. The event log stays the only truth. The remote item is a view of the question plus a place to answer, and wf only ever reads one thing back from it: an answer.
- **Parsing free-form remote text cleverly.** Guessing which option a chatty comment meant turns prose into picks by accident, the same trap structured questions avoided. A pick needs an explicit, simple form (open question 4). Anything else is an answer outside the options.
- **Signing remotely.** Having the remote service or the adapter hold a key, or verifying the remote identity cryptographically, is Next #1 and #2 (signed runner events, principals) and #10. The allowlist plus the owner's local signature is the whole trust model for this cycle.
- **Answering a run that isn't live.** `wf reply` refuses a run with no runner, and a remote answer can't do more than `wf reply` does. Resuming or queueing for a stale or paused run is a separate problem (open question 6).
- **One more state store.** The mapping from questions to remote items is bookkeeping, not part of a run's history. Don't append it to run event logs unless the owner decides it belongs there (open question 3).

## No Gos

- Doesn't forward owner steps (`waiting`), or `blocked`, `stale` or `paused` entries, and doesn't accept remote answers to owner steps.
- Doesn't receive webhooks or run any listener. Answers arrive by polling only.
- Doesn't ship the private decision-card adapter, or any adapter besides GitHub Issues and Fizzy.
- Doesn't create work items or runs from remote services (intake).
- Doesn't let a remote identity do anything but answer an open question. It can't dismiss, resume, stop or start runs.
- Doesn't change `wf ask`, `wf reply`, the TUI's reply form, or how the agent receives an answer.
- Doesn't replace herdr notifications. They keep working beside hooks.

## Open questions for the owner

Every UX and significant design choice below is the owner's. Each has options and a recommendation. Nothing here is decided.

1. **Protocol shape.**
   - a. One-shot process per call: wf runs the adapter with a verb (`forward`, `poll`, `close`), sends one JSON object on stdin, and reads one JSON object on stdout. The fields: `version`, `hook` (its config table), `question` (`key`, `run`, `project`, `workflow`, `step`, `role`, `text`, `options[{label, description}]`, `asked_at`), the remote `ref` from an earlier `forward`, and the result's `ref` / `answers[{key, ref, author, text, pick?, at}]` / `error`.
   - b. A long-lived process speaking JSON lines, started once and kept running, with the same verbs as messages.
   - c. One-shot, with one verb `sync`: wf sends every open question and its known refs, and the adapter returns refs and answers for all of them.

   *Recommendation: a, with `poll` taking every open ref in one call.* One-shot is the easiest kind of adapter to write and debug in any language. Batching the poll keeps API calls down, and a push relay can later hand wf the same `answers` shape.

2. **Where hooks are configured, and how an adapter is named and found.**
   - a. A `[hooks.<name>]` table in the user config.toml: `adapter` is a command name looked up on PATH (or an absolute path), and the rest of the table is passed to the adapter as is. It covers every project.
   - b. As a, plus an optional per-project override in the project's settings, so a project can add or turn off hooks.
   - c. Per workflow: `workflow.rb` declares hooks.

   *Recommendation: a.* The owner's attention spans projects, and the inbox already does. Per-project overrides can wait for a real need. (The config reader takes only strings and string lists today, so the passed-through settings would be strings too.)

3. **Idempotent forwarding: the key and where the mapping lives.**
   - a. Key a question by its `question.asked` event id (`<run>:<seq>`, plus the project's state root, since run ids repeat across projects). Keep a per-hook state file of key → remote ref, last poll and last error, in wf's user state directory.
   - b. Same key, but record `hook.forwarded` events in the run's own log, so `wf show` and replay see them.
   - c. No local state: the adapter finds its item by a marker embedded in the remote item (a hidden key in the body or a label).

   *Recommendation: a, with the adapter also embedding the key in the remote item.* The run's log stays the history of the run, not of delivery attempts. The embedded key lets a lost state file be rebuilt without duplicate issues.

4. **GitHub Issues.**
   - Where: a. one repo named in the hook config (a private inbox repo); b. the project's own repository; c. per project, defaulting to a.
   - Shape: one issue per question, titled with the question's first line, with labels `wf` and `wf:<project>`, and the options listed in the body.
   - Picking: a. a comment whose first line is just a number or an option's label (`2`, `Tabs`), with the rest as the note; b. a slash command, `/pick 2 note...`; c. a reaction or checkbox per option.
   - Closing: a. wf comments the outcome and closes the issue once the answer is recorded, whether it came from GitHub or from elsewhere; b. it closes only on delivery to the agent; c. it leaves the issue open and only labels it.

   *Recommendation: repo a, picking a, closing a.* One inbox repo is one place to watch from a phone. A bare number is the fewest keystrokes and mirrors `wf reply --pick`. Closing on record keeps "open" meaning "needs you".

5. **Fizzy.**
   - Where: a. one board named in the config, with a card per question in a fixed column (for example "Waiting on you"); b. a board per project; c. the column per project, on one board.
   - Answering: a comment, with the same pick rule as GitHub (question 4).
   - When answered: a. move the card to a "Done" column; b. close the card; c. both, moving it, then closing it once the answer is delivered.

   *Recommendation: one board, a comment answers, close the card.* It matches GitHub's behaviour, so the owner learns one rule. Columns can come later if the board fills up.

6. **Answered locally first, or closed before a remote answer.**
   - a. On the next poll, wf tells the adapter to close the remote item with a short outcome ("answered in wf: picked Spaces", or "question closed: the step ended"). A remote answer that arrives later is ignored and noted on the item.
   - b. Leave the remote item open and only mark it stale.
   - c. A remote answer to a question that is closed or not live (a stale or paused run) is held and applied when the run comes back.

   *Recommendation: a.* An item that stays open invites an answer that will never land. Holding answers for runs that aren't live, as in c, quietly gives a remote answer more power than `wf reply` has.

7. **Where polling runs, how often, and back-off.**
   - a. In the daemon, in its own thread, which forwards new questions and polls every open one on a fixed interval of about 30s per hook. Back-off is exponential per hook on errors, capped at a few minutes, and resets on success.
   - b. A separate `wf hooks poll` command (one pass), run by the owner, cron or a systemd timer.
   - c. Both: the daemon runs the loop, and `wf hooks poll` does one pass by hand for testing and for anyone not running the daemon.

   *Recommendation: c.* The daemon is already the always-on part, and a one-shot command makes adapters easy to test and gives the push relay something to trigger later. (The interval is the owner's call. The daemon's signing needs the owner key readable by it.)

8. **How failures surface.**
   - a. `wf hooks` and `wf daemon status` show each hook's state and last error, with full detail in the daemon's log.
   - b. As a, plus a single line in the TUI's header or inbox while any hook is failing, and an "ignored answer from <who>" note there too.
   - c. As b, plus a herdr notification when a hook starts failing.

   *Recommendation: b.* A failing hook means questions silently aren't reaching the owner, so it has to show where the owner already looks. Notifications can come after real use shows they're needed.

9. **Should the recorded answer say it came through a hook?**
   - a. Yes: `question.answered` carries `via: {hook, remote_author, remote_ref}`, and `wf show` displays it.
   - b. No: it's an owner answer like any other, and the remote author is noted only in the hook's own state.

   *Recommendation: a.* The owner key signs for someone else here, so the log should say who actually answered and where. It's also the audit trail principals (Next #2) will want.

10. **Where adapters live.**
    - a. In this repo under `adapters/` (or `hooks/`), installed with wf, with the protocol documented in the README.
    - b. A separate public repo or gem per adapter.
    - c. One separate public repo holding all the first-party adapters.

    *Recommendation: a.* Two small scripts are cheaper to keep in step with a protocol that's still changing when they live beside it. They can move out once the protocol settles, or a third adapter arrives.

11. **Appetite.**
    - a. One small cycle: the protocol, the loop and GitHub only, with Fizzy following as a single slice later.
    - b. One cycle (M): the protocol, polling in the daemon and `wf hooks poll`, the status surface, and the GitHub and Fizzy adapters.
    - c. Two cycles: the core and GitHub, then Fizzy plus push readiness.

    *Recommendation: b.* A second adapter on a different service is what proves the protocol isn't GitHub-shaped, and both adapters wrap existing CLIs.

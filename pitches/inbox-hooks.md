---
status: complete
pitched: 2026-12-10
started: 2026-12-10
completed: 2026-12-11
audited: ~
slices: cycles/archive/inbox-hooks/
---

# Inbox hooks: agents' questions go out, the owner's answers come back

An agent's question should reach the owner wherever the owner already works, such as a GitHub issue, a Fizzy card or a private decision-card app, and the answer given there should come back to the agent as if the owner had typed `wf reply`. wf only has to speak one small protocol. Each service gets its own adapter, a separate program anyone can write.

## Problem

**A question waits until the owner looks at wf.** `wf ask` puts a question in the inbox, and the agent's step waits on it. The owner only sees it in `wf inbox`, in `wf tui`, or in a herdr notification on the machine running wf. Away from that machine, the owner has to SSH in and open the TUI. Most questions take seconds to answer, but they sit for hours because nobody saw them.

**The owner already has places where decisions get made.** Issues, a kanban board, or a private decision-card app built for answering one question at a time from a phone. wf can't put a question in any of them, and an answer given there can't reach the agent. The owner ends up copying the question out and typing the answer back in by hand.

**There's no way to add a service without changing wf.** The only outbound channel is the herdr notification, which is built into wf. Every new destination would mean new code in wf's core, plus a release, and a private destination can't ship in a public repo at all.

**Remote answers on the roadmap are a long way off.** Peer to peer (Next #10, stage b: remote answers) needs signed runner events, principals and a sidecar first. Meanwhile, a polled issue tracker is enough to answer a question from a phone today.

## Appetite

One cycle (M), decided by the owner: the core and both adapters. The scope is forwarding open `asked` inbox entries to services and bringing their answers back, by polling, through adapters wf calls, with a GitHub Issues adapter and a Fizzy adapter to prove it. Owner steps, push delivery and everything else in the inbox stay as they are.

## Where this sits on the roadmap

- **Not Next #10 (peer to peer).** That's the owner signing from any device, with a runner that orders answers from peers. Here the owner's own machine signs on the owner's behalf, after checking that the remote answer came from an identity on the whitelist. It's a bridge until #10 exists, and it shouldn't be designed as its transport.
- **Not Next #5 (plugins).** Plugins are blocks workflows are built from. Adapters sit outside any workflow: they see the owner's inbox, not a run's steps.
- **Room for Next #6 (intake).** An adapter that can read a service could one day propose work items from it. That's out of scope here (see No Gos), but the protocol shouldn't make it impossible.
- **Room for push.** A webhook relay for non-public services is planned as a separate project. Its job will be to tell wf "something changed, look now" instead of wf asking every so often. This pitch builds only polling, but the protocol should let an answer arrive by either route without changing the adapters.

## Solution

### Decided by the owner

1. **Adapters are executables that speak JSON over stdin and stdout.** Any language works. The GitHub and Fizzy adapters are small scripts wrapping the `gh` and `fizzy` CLIs. wf's core learns the protocol and nothing about any particular service.
2. **Trust is a per-hook whitelist.** Each hook's config names the remote identities whose answers count, such as a GitHub login or a Fizzy user. An answer from anyone else is ignored and noted. An accepted answer is recorded exactly as `wf reply` records one: signed locally with the owner key, through the same path, so the run sees an ordinary owner answer. Unsigned answers are ignored, as they are today.
3. **Questions only, at first.** Hooks forward `asked` entries (an agent's `wf ask`) and bring back their answers, including a pick of one of the question's options. `waiting` (owner steps), `blocked`, `stale` and `paused` entries stay local.
4. **Pitch first, then a cycle of slices.**

### Decided by the owner (2026-12-10)

5. **The protocol: one process per call.** wf runs the adapter executable once per call, with a verb: `forward`, `poll` or `close`. It writes one JSON object to the adapter's stdin and reads one JSON object from its stdout. `poll` takes every open item of the hook in a single call, so a poll pass costs one process and as few API calls as the service allows. The protocol is written down as a spec before either adapter is built, and an answer reported by `poll` has a shape a push relay could hand wf later without changing the adapters.
6. **Config: `[hooks.<name>]` in the user's config.** Hooks are tables in `$XDG_CONFIG_HOME/wf/config.toml`. `adapter` is a command looked up on PATH first, then among the adapters bundled with wf (`adapters/`), so the first-party adapters work without a link step and the owner's own copy wins. The same table holds the whitelist (`whitelist`) and the adapter's own settings, which wf passes to the adapter as they are. A hook covers every project. There are no per-project or per-workflow hooks.
7. **Keys and idempotency.** A question is keyed by its `question.asked` event id, `<run>:<seq>`, plus its project, since run ids repeat across projects. A state file per hook, in wf's user state directory (`$XDG_STATE_HOME/wf/`), maps each key to its remote item. The adapter also embeds the key in the remote item, so a lost state file can be rebuilt without creating a second item. The mapping is bookkeeping, not history: nothing is appended to a run's log for it.
8. **Polling runs in two places.**
   - The daemon runs it in its own thread, polling each hook about every 30 seconds. On errors a hook backs off, up to a cap, and returns to 30 seconds once a call succeeds.
   - `wf hooks poll` does one pass and exits, for manual runs, timers and debugging, and for anyone not running the daemon.
   Both sign answers with the owner key, so the daemon must be able to read it.
9. **GitHub Issues.**
   - Each question is one issue, titled with the question's first line and labelled `wf` and `wf:<project>`.
   - The repository comes from a mapping in the hook's config, from project to repository. An optional `default_repo` catches projects with no mapping. Without it, an unmapped project's questions aren't forwarded, and `wf hooks` says why.
10. **The 👍 is the send button.** When wf forwards a question with options, the adapter posts one comment per option. An answer is sent only when a whitelisted user puts a 👍 on a comment:
    - A 👍 on one of wf's option comments picks that option. A comment of their own that the same person posted before the 👍 becomes the pick's note. A comment posted after the 👍 is not part of the answer.
    - A 👍 on their own comment is an answer outside the options: that comment is the answer's text, with no pick, delivered as `wf reply "<text>"` would be (since 0.5.0, a plain answer to a question with options tells the agent none was picked and to reconsider).
    - On a question without options, a whitelisted comment answers by itself, with no 👍 needed. The 👍-on-own-comment path works there too. On a question with options, a comment without a 👍 answers nothing.
    Fizzy follows the same rule with its comment reactions, so the owner learns one rule.
11. **The first completed answer wins.** Signals that come after it are ignored and noted, except the same person's while their answer is only held (13).
12. **Closing.** A question's remote item is closed with a comment saying how the question ended, whenever it ends: answered remotely, answered locally first (`wf reply` or the TUI), or ended unanswered because its step or its run ended. A remote reply after that is ignored. The closing comments' exact wording is drafted in the cycle and reviewed by the owner before it ships.
13. **An answer to a run that isn't live is held.** A question whose run is stale or paused keeps its remote item open. A completed answer that arrives meanwhile is neither refused nor closed: wf holds it as pending in the hook's state, and records it once the run is live again, if the question is still open by then. Until it is recorded it follows its author's latest choice, which a newer 👍 of theirs changes and a removed one withdraws; on a question without options a later comment of theirs alone does not change it, until they 👍 it or delete the first; nobody else's replaces it. If the question ends first, the item is closed with its outcome as usual, and the held answer is dropped and noted.
14. **Fizzy.** Questions go to one board named in the hook's config, optionally into one column. Answers follow the same 👍 rule as GitHub. wf closes the card once the question has ended.
15. **Failures show where the owner looks.** A failing hook shows in `wf hooks`, in `wf daemon status` and in the daemon's log. The TUI shows a line while any hook is failing, and a note when a remote reply is ignored, because its sender isn't on the whitelist or its question has closed.
16. **The answer says it came through a hook.** `question.answered` gains an optional `via`: the hook's name, the remote author and the remote item's URL. It is signed with the owner key like the rest of the answer, and shown in the run's history and in the TUI. This changes a core event, so the cycle records it in LEAKS.
17. **The adapters live in this repository**, under `adapters/` (for example `adapters/github-issues` and `adapters/fizzy`), beside the protocol they speak.
18. **Appetite: one medium cycle** for the core and both adapters.

### What the owner sees

The owner configures a hook once:

```toml
[hooks.github]
adapter = "wf-hook-github"
whitelist = ["octocat"]
# the adapter's own settings: which repository each project's questions go to

[hooks.fizzy]
adapter = "wf-hook-fizzy"
whitelist = ["owner@example.com"]
board = "Agent questions"
column = "Waiting on you"
```

When an agent asks a question, it appears in each configured service shortly after it appears in `wf inbox`. It shows the question, the run, the step, the role and the options, each option as a comment of its own.

```
Tabs or spaces for the config file?

run r-3f2a · acme/storefront · build · dev

👍 the option you pick, below. To add a note, comment first,
then 👍 the option. To answer in your own words, comment
and 👍 your own comment.
```

```
1. Spaces — matches the rest of the repo (recommended)
```

```
2. Tabs — matches .editorconfig
```

The owner answers there with a 👍. On the next poll, wf records the answer, the agent receives it as it would a `wf reply` (a pick with an optional note, or an answer outside the options with the instruction to reconsider), and wf closes the remote item with a comment saying how it was answered.

```
$ wf show r-3f2a
...
asked    build  dev  Tabs or spaces for the config file?
answered picked: Spaces   via github (octocat)
```

A reply from someone who isn't on the whitelist does nothing to the run. wf notes it in the TUI and in `wf hooks`, and the remote item stays open.

A question answered in the TUI or with `wf reply` first is closed on the remote side too, with a comment saying it was answered in wf. So is a question whose step or run ends before anyone answers.

A command lists the hooks and their health, and `wf hooks poll` runs one pass by hand:

```
$ wf hooks
github  wf-hook-github  ok      2 open, last poll 12s ago
fizzy   wf-hook-fizzy   failing since 10:42: fizzy: not authenticated
```

## Rabbit Holes

- **Building push now.** Webhooks need a public endpoint, and wf and its agents run on machines that aren't public. That's the job of the planned relay project. Here, only keep the protocol free of anything that assumes polling, such as an adapter that must be asked before an answer can arrive. Don't build a listener.
- **A plugin system inside wf.** Loading adapters as Ruby, a gem registry, or adapter discovery beyond "a program wf can run" would grow the core this design keeps small. An adapter is an executable and a config entry.
- **A long-lived adapter process.** One process per call is the decided shape. Keeping adapters running, or speaking JSON lines, adds lifecycle and restart handling for no gain at a 30-second interval.
- **Making the remote service the source of truth.** It's tempting to sync state both ways, with edits, reopens and labels flowing back. The event log stays the only truth. The remote item is a view of the question plus a place to answer, and wf only ever reads one thing back from it: an answer.
- **Parsing free-form remote text cleverly.** Guessing which option a chatty comment meant turns prose into picks by accident, the same trap structured questions avoided. A pick is a 👍 on an option's comment, and nothing else. A comment counts only when the owner sends it with a 👍 (or, on a question without options, by itself), and then only as text: the note of a pick, or an answer in the owner's own words.
- **Signing remotely.** Having the remote service or the adapter hold a key, or verifying the remote identity cryptographically, is Next #1 and #2 (signed runner events, principals) and #10. The whitelist plus the owner's local signature is the whole trust model for this cycle.
- **Answering a run that isn't live.** `wf reply` refuses a run with no runner. A remote answer is only held until the run is live again, then recorded through the same path as `wf reply`, with the same checks. Resuming the run, or queueing answers in its log, is a separate problem.
- **One more state store.** The mapping from questions to remote items is bookkeeping in the hook's state file, not part of a run's history. Don't append it to run event logs.

## No Gos

- Doesn't forward owner steps (`waiting`), or `blocked`, `stale` or `paused` entries, and doesn't accept remote answers to owner steps.
- Doesn't receive webhooks or run any listener. Answers arrive by polling only.
- Doesn't ship the private decision-card adapter, or any adapter besides GitHub Issues and Fizzy.
- Doesn't configure hooks per project or per workflow.
- Doesn't resume a stale or paused run to deliver a held answer.
- Doesn't create work items or runs from remote services (intake).
- Doesn't let a remote identity do anything but answer an open question. It can't dismiss, resume, stop or start runs.
- Doesn't change `wf ask`, `wf reply`, the TUI's reply form, or how the agent receives an answer. The only change to an event is `question.answered`'s optional `via`.
- Doesn't replace herdr notifications. They keep working beside hooks.

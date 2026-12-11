---
status: complete
pitched: 2026-12-11
started: 2026-12-11
completed: 2026-12-11
audited: ~
slices: cycles/archive/trust-and-step-hooks/
approved: 2026-12-11 (the owner: the pitch and its wording)
---

# Trust and step hooks: approve a workflow or a gate from where you already work

Inbox hooks took agents' questions to a GitHub issue or a Fizzy card and brought the answers back. This pitch sends the other two things that stop work until the owner comes to the machine: a step waiting for the owner, such as a merge gate, and a workflow wf won't run because nobody has trusted its code. For a team that opts in, the end goal is almost no need to open wf or its TUI at all.

## Problem

**The gate still needs the machine.** Since inbox hooks, an agent's question reaches the owner's phone. The step after it, "deliver it, or send it back?", does not. The owner answers three questions from a phone and then finds the run parked for the night on an approve step that takes one tap.

**A workflow edit stops everything, and nobody is told.** Any change to a workflow makes wf refuse to run it until someone types a trust command with a 64-character digest. Workflows change often while a project settles. When an agent or a teammate starts the run, the refusal lands in their terminal, which the owner may never see. Nothing shows up in the inbox, because there's no run.

**The refused run is forgotten.** Even after trusting the code, someone has to come back and type the same run again.

**Teams can't adopt wf halfway.** A team working in an issue tracker can answer agents there but has to SSH into one machine to approve their work. That machine stays the bottleneck.

## Appetite

One cycle, a large M, decided by the owner: steps first, released early, then trust requests. About 13 to 15 slices, against 13 for inbox hooks. Steps reuse most of what inbox hooks built, at about 4 slices. Trust requests are the rest: wf has no place to keep a refused run, no record of previously trusted code, and no way to post something too long for one post.

If it runs over, cut in this order:
1. Trust requests on Fizzy (the owner's choice). Steps still go to both services; a trust request goes only to GitHub Issues.
2. Follow-up comments: what doesn't fit one post can only be approved in wf. This changes decision 6, so it's the owner's cut to make.

## Where this sits on the roadmap

- **It continues inbox hooks** (complete, 0.7.0) and reverses three of its No Gos; see below.
- **Not Next #10 (peer to peer), #1 or #2 (signed runner events, principals).** The owner's machine still signs for a whitelisted remote person. This makes that bridge carry more weight, so it makes #2 more pressing.
- **Not starting runs remotely.** The only runs a remote person can start are ones somebody already tried to start on the machine. Starting new ones is the next pitch in this line, and Next #6 (intake) is its neighbor.
- **Sequencing: `detach`** is on master (0.8.0), and this branch has it. A detached run's open step counts as the same visit to that step: the daemon's child goes on waiting on the turn already open.

## What this reverses from inbox hooks

| Inbox hooks said | Now |
|---|---|
| Doesn't forward owner steps (`waiting`), and doesn't accept remote answers to them | It does both, for a hook that opts in. `blocked`, `stale` and `paused` entries still stay local |
| A remote identity can't do anything but answer an open question. It can't start runs | It can also answer an owner step, and trust a workflow and start the runs refused for it. It still can't dismiss, resume, stop, or start any other run |
| The only change to an event is `question.answered`'s optional `via` | An owner step's answer gains the same signed `via` |

Everything else there stands: polling only, a hook covers every project, the 👍 is the send button, the event log is the only truth.

## Solution

### Decided by the owner (2026-12-11)

1. **Scope: trust requests and owner steps.** Owner steps are the inbox's `waiting` entries, such as an approve or merge gate. Starting runs remotely comes later.
2. **The whitelist is the only safeguard**, as for questions. The owner chose this, knowing the risk below, over a separate login for wf, a one-time code, or a local approval. The cycle adds no other protection against it.
3. **A trust request goes out when `wf run` is refused** because the workflow isn't trusted, with or without `--background`. Editing the file sends nothing.
4. **One 👍 approves both.** It trusts exactly the code shown, and wf starts the refused run (or runs, 12) in the background with its original request and inputs. So the request shows what will run.
5. **Opt-in per hook.** A hook's `sends` setting lists what it sends. Without it, a hook sends only questions, so upgrading changes nothing.
6. **What a trust request shows.** The workflow in full the first time, and after that what changed since the version last trusted. What doesn't fit one post continues in follow-up comments. If it's still too long, the request says so and can only be approved in wf. A request that isn't shown in full can never be approved remotely.
7. **Out of date.** A 👍 on a request whose workflow has changed since does nothing. wf closes it as out of date and sends a new request with the current code. What's approved is always what runs.
8. **Every owner step goes out** through a hook that sends steps, with one comment per exit. No workflow has to change.

### Decided by the owner, on the draft's questions (2026-12-11)

9. **Public repositories are blocked, unless a setting says otherwise.** A trust request isn't sent to a public GitHub repository unless the hook has `public_trust = "yes"`. Questions and steps aren't affected.
10. **wf checks its own posts before trusting.** If any post of the request was edited or deleted since wf sent it, a 👍 does nothing; wf closes the request and sends it again.
11. **👍 trusts and runs, 👎 declines**, both on one comment, posted after everything else so nothing can be approved until all of it is shown. The same whitelist applies, and the earliest completed signal wins. A decline covers every run waiting on that request, and those runs aren't asked about again until the code changes. On questions and steps a 👎 means nothing.
12. **One request, however many runs.** Different runs refused for the same code wait on one request, and one 👍 starts them all. A later one is added to the open item as a comment of its own. The owner accepts that a run can be added after they've read the request.
13. **Trusting the code in wf starts the waiting runs too**, right away, in the background. This goes for anything that trusts that code, even when the request couldn't be approved remotely. `wf trust` and the TUI say which runs started.
14. **A step's item shows the run's request and the latest step's report** with its question.
15. **A request expires after 7 days.**
16. **One cycle**, steps first and releasable early; Fizzy trust requests are the first thing cut.

### Decided by the owner, approving the pitch (2026-12-11)

17. **The same run typed again after trusting started it is turned away once.** `wf: this run already started when the workflow was trusted: r-3f2a. Run the same command once more to start another`. Typing it once more starts it. It applies only while the run that trusting started is live.
18. **The same code in two projects is approved at once.** Each project has its own request, so one client's request never shows in another's tracker, but a 👍 on either starts both projects' waiting runs.
19. **The wording is approved** as it stands under "Wording", with the 👍 line of "React here" as it is there.

### The risk, plainly

A 👍 from a whitelisted login now runs code on the owner's machine, as the owner.

- **An agent can approve itself.** An agent running as the same user, with a whitelisted service login within reach (the same `gh` login, say), can ask wf to run a workflow it just edited and 👍 its own request. It can pass its own merge gate the same way. On the machine itself this is little new: an agent running unconfined as the owner can already run `wf trust`, which refuses nobody, and then start the run itself.
- **What's new is the reach.** Anyone holding a whitelisted login, from anywhere, can get code onto the machine: a stolen token, a lost phone, an agent in a sandbox that has the login but not the machine, or whoever runs the service.
- **A 👍 can start more than its giver read.** A run added a moment before or after the 👍 starts with the others, and so do runs waiting on the same code in another project.
- **Trust doesn't expire and isn't per project.** Approved code is trusted for every project from then on, and wf has no command to take it back. The scripts and prompt files a workflow uses aren't covered, so the request says so.

The README says this where it explains the setting. The cycle records it in LEAKS:

> **A whitelisted remote login can run code here.** With a hook that sends `trust`, a 👍 from a login on its whitelist trusts a workflow and starts every run waiting for it, including any added after they read the request; with `steps`, it passes an owner gate. wf checks only the login the service reports. An agent running as the same user with such a login can approve its own request. The owner chose the whitelist alone over a separate login, a one-time code or a local approval (2026-12-11). **Cost later:** high if the login leaks; principals (Next #2) should replace it with the remote person's own signature.

### Turning it on

```toml
[hooks.github]
adapter = "wf-hook-github"
whitelist = ["octocat"]
sends = ["questions", "steps", "trust"]
default_repo = "example/inbox"
```

A hook can leave questions out, for example `sends = ["trust"]`. An unknown word is a config error. Trust requests go to a public repository only with one more line, `public_trust = "yes"`; without it the request isn't sent and `wf hooks` says why.

### An owner step

When a run reaches an owner step, an item appears in each hook that sends steps:

```
Deliver it, or send it back with changes?

The run's request:
  add a copy-to-clipboard button

The latest report (verify, done):
  412 tests, 0 failures

run r-3f2a · acme/storefront · gated · approve

👍 the answer you pick, below. To add a note, comment first,
then 👍 the answer. A comment without a 👍 does nothing.
```

```
1. approve
```

```
2. changes
```

A 👍 on an exit answers the step as `wf answer` would, with the same person's earlier comments as its text. A 👍 on a comment of one's own answers nothing, because a step has to end in one of its exits. wf can't tell which exits need words (a `changes` with no note says nothing to the builder), so as with `wf answer`, a bare 👍 is accepted.

**An approval belongs to one visit to one step.** When a run comes back to the same step, that's a new item, and a late 👍 on the old one can't answer it. A run that's paused or stale holds the answer until it's live again, as for questions.

### A trust request

```
$ wf run fix "add a copy-to-clipboard button"
wf: workflow.rb is not trusted (sha256 4be1…). Review it, then run: wf trust 4be1…
wf: or approve it in github, where a request is on its way. Either way, this run then starts by itself in the background
```

The command doesn't wait. It exits 1 as it does today, so scripts and agents that start runs see the same refusal. The request goes out on the next pass of the hooks:

```
Trust this workflow and start a run?

This run was refused because its workflow isn't trusted yet:

  project    acme/storefront (branch main)
  workflow   fix
  request    add a copy-to-clipboard button
  input      pr = 42

What changed since the version you trusted on 2026-12-03:

  --- workflow.rb
  +++ workflow.rb
  @@ ...

Trusting it lets this code run on your machine, as you, in any
project, from now on. Scripts and other files it uses are not shown.

To answer, react to the comment below headed "React here".
Nothing else here counts.
```

Then any follow-up comments, and last:

```
React here

👍 trust this workflow and start every run waiting on it
👎 decline
```

If a different run is refused for the same code while that's open, it's added:

```
Also waiting:

  workflow   fix
  request    rename the export menu
  branch     main

A 👍 above now starts this run too, and a 👎 declines it.
```

The same run refused again adds nothing.

**On a 👍**, wf checks that its posts still say what it wrote and that the workflow is still the code shown. It then trusts the code, starts every waiting run, and closes the item saying which started. From then on those runs' questions and steps come through the same hooks.

**On a 👎**, nothing is trusted and no waiting run starts. A declined run can still be run by trusting the code in wf and typing it again.

**Trusting the code in wf** starts the waiting runs the same way, whether or not the request had gone out yet:

```
$ wf trust 4be1…
wf: trusted 4be1…
wf: r-3f2a started in the daemon (acme/storefront, fix)
wf: follow it with: wf show r-3f2a@acme/storefront, or wf tui
```

If a workflow name is mistyped or an input is missing, wf can only find that out after trust, because checking means running the file. The code is then trusted, that run doesn't start, and the closing comment (or `wf trust`) says why.

### What will be posted

Anyone who can read the issue tracker or board can read what's posted there: a workflow's whole source with its prompts, each run's request and inputs, secrets included, and steps' reports. It also goes out in notification emails, which can't be taken back. wf doesn't redact, since a request with something hidden can't be approved. A hook covers every project on the machine, so one client's code can reach another's board if the hook's settings map it there. The README says so beside the setting.

### Wording, approved by the owner (2026-12-11)

**Refusal, after today's line:**
- New: `wf: or approve it in github, where a request is on its way. Either way, this run then starts by itself in the background`
- Added to an open request: `wf: or approve it in github, where this run is being added to the waiting request. Either way, it then starts by itself in the background`
- The same run again: `wf: this run is already waiting for that; it starts by itself in the background once the workflow is trusted, here or in github`
- Declined before: `wf: this run was declined in github. To run it, trust the workflow, then run it again`
- Too many waiting: `wf: 10 runs are already waiting for this workflow to be trusted, so this one is not added. Run it again once it is`
- Typed again after trusting started it (17): `wf: this run already started when the workflow was trusted: r-3f2a. Run the same command once more to start another`
- Too long: `wf: this run's request is too long to show in github, so it is not waiting there. Trust the workflow, then run it again`
- No daemon, as one more line: `wf: the daemon is not running, and nothing is sent or started until it is: wf daemon start`

Two hooks read `github or fizzy`.

**The trust item.** Title: `Trust and run fix? (acme/storefront)`. Body, added-run comment and "React here" comment as above, with these variants:
- First time: `The workflow, in full:`
- More than one run from the start: `These 2 runs were refused because their workflow isn't trusted yet:`
- Started by an agent in a run: a line `asked by   dev, in run r-77c0`
- Continued: `Continues in the next 2 comments.` and, on each, `Part 2 of 3`
- Too long: `It's too long to show here, so it can't be approved here. Review it in wf, then run: wf trust <digest>. The run then starts by itself.`, with no "React here" comment; runs added later end with `It starts once the workflow is trusted in wf.`

**A public repository**, in `wf hooks`: `not forwarded: example/inbox is public; trust requests go there only with public_trust = "yes"`

**`wf trust`, after `wf: trusted <digest>`:**
- Each run started: `wf: r-3f2a started in the daemon (acme/storefront, fix)`, then once `wf: follow it with: wf show r-3f2a@acme/storefront, or wf tui`; after several, `wf: follow them with: wf tui`
- One that couldn't start: `wf: not started (acme/storefront, fix "rename the export menu"): <wf's reason>`
- Code changed since: `wf: not started (acme/storefront, fix "rename the export menu"): its workflow has changed since`
- No daemon: `wf: 2 waiting runs start once the daemon runs (wf daemon start)`

It exits 0 in every case, since the trust itself worked.

**The TUI.** The review screen, when runs are waiting: `trusting this starts 2 waiting runs`. The notice after `t`:
- `trusted; started r-3f2a`
- `trusted; started 2 runs`
- `trusted; started 1 of 2 runs: <the first reason>`
- `trusted; 2 runs start once the daemon runs`

**The step item.** Title: the question's first line, as for questions. Body as above. Too long: `This is too long to show here, so it can't be answered here. Answer it in wf: wf answer --run <run> <exits>`.

**Closing a step item**, all approved for inbox hooks and reused as they are:
- `Answered via github (octocat): picked approve.`
- `Answered via fizzy: picked approve.` (answered through another hook, its author left out)
- `Answered in wf.`
- `Closed: the run ended (interrupted) before an answer.`

**Closing a trust item.** One run:
- `Approved via github (octocat). Started run r-3f2a.`
- `Approved via fizzy. Started run r-3f2a.` (through another hook)
- `Approved via github (octocat), but the run didn't start: <wf's reason>`
- `Approved on another project's request. Started run r-3f2a.` (the same code, 👍ed there)
- `Trusted in wf. Started run r-3f2a.`
- `Trusted in wf, but the run didn't start: <wf's reason>`

Several runs: the same openings, then a count and a line for each:

```
Approved via github (octocat). Started 2 of 3 runs.

- r-3f2a: fix, "add a copy-to-clipboard button"
- r-91be: fix, "rename the export menu"
- not started: fxi, "raise the upload limit": no workflow :fxi
- waiting on a new request: gated, "drop the old API": its workflow has changed since
```

The last line's kind appears only when some of the runs' checkouts have newer code. Nothing trusted:
- `Declined via github (octocat). Nothing was trusted or started.`
- `Declined via fizzy. Nothing was trusted or started.` (through another hook)
- `Out of date: the workflow changed after this was sent. Nothing was trusted or started. A new request follows.`
- `Out of date: the workflow changed after this was sent, to a version you already trust. Nothing was started; run it again in wf.`
- `Edited: a post here was changed or deleted after wf sent it. Nothing was trusted or started. A new request follows.`
- `Expired after 7 days. Nothing was trusted or started.`
- `Closed: the project isn't where it was any more. Nothing was trusted or started.`

### Decided while shaping

Engineering choices, the owner's to overrule:

- **One request per project and code.** Different runs of one project refused for the same code share it. A run is the same run when its workflow name, request, inputs and directory match.
- **The same code in two projects makes two requests**, so one client's request never appears in another's tracker. Each shows what changed since the version its own project last trusted. Approving either starts both projects' runs (decision 18) and closes both items. A decline covers only its own project's runs.
- **Where runs wait.** With wf's own state for the user, not in a run log: a refused run has no id until it starts. They're kept only when some hook sends trust requests, so without one `wf run` and `wf trust` do exactly what they do now. `wf hooks` lists the runs waiting; `wf inbox` doesn't.
- **Which runs a 👍 starts.** All that are waiting when wf reads it, including one refused after the 👍 was given but before the next pass. A run already declined or expired never starts.
- **👍 and 👎 both there**: the earlier one counts, whoever gave it, and one taken back before wf reads it doesn't count. With no daemon an approval is held, and follows its author's latest choice as held answers do.
- **What's trusted is what was sent, never what's there now.** wf trusts the code it kept. Each run is checked against its own directory, as checkouts of one project can differ: those still at that code start, the others move to a new request. If none is at that code, nothing is trusted.
- **Trust starts a run only at the code the run was refused for.** Trusting an older or newer version in wf starts nothing. If the newer one is now in place and trusted, the old request closes as out of date.
- **The post check** covers the item itself and every comment wf made on it, added runs included. It happens when a 👍 is read; a 👎 counts regardless. If the posts can't be read, nothing is trusted in that pass. An edit undone before wf looks can go unseen where the service keeps no edit time.
- **An edit to the workflow alone closes nothing.** An outdated request is replaced when somebody 👍s it or a run is refused at the new code, and its waiting runs move to the new one. So editing doesn't fill the tracker (decision 3).
- **7 days from when the request went out**, for all its runs; a resent request starts over. A run refused again after expiring is asked again. If someone deletes the item on the service, its runs go on waiting in wf until then, and another refusal sends it again.
- **Runs start as if typed at the moment of approval**: same directory, the checkout as it is then, whatever its branch or uncommitted changes, and all at once. Runs of a workflow without worktrees share a checkout, as they would if typed together.
- **Each waiting run starts once**, even when two hooks report a 👍 at once, wf is killed halfway, or somebody trusts the code in wf at the same moment. One that can't start isn't tried again, and doesn't hold up the others.
- **Starting needs the daemon.** Code trusted in wf with no daemon is trusted at once, and its waiting runs start when the daemon does, if they haven't expired and the code is unchanged. A remote approval read without a daemon is held, trusting nothing.
- **"Last trusted"** is the code of the project's latest run whose code is trusted, which wf already keeps with the run. Code that was trusted but never run shows again as a change, which errs toward showing more. With no such run, the request shows the workflow in full.
- **An approved run gets the daemon's environment, not the one it was asked from.** A run asked for by an agent could carry a `PATH` the request doesn't show. A run started by `wf trust` or the TUI gets the environment of whoever typed that, as `wf run --background` does.
- **Typing a waiting run by hand takes it off the list**, so a run whose code was trusted while the daemon was down doesn't start twice.
- **Where a trust came from** is kept with it: the hook, the person and the item. It's a note, not a signature, as trust has neither today.
- **At most 10 runs wait per project**, so an agent retrying with a new request each time can't flood the tracker.
- **Code is shown as code.** Everything that came from the workflow, the request or the inputs is displayed literally, with invisible characters made visible. Otherwise a comment could hide code from the reader, mention strangers, or pass for wf's own words.
- **Old adapters refuse rather than cut.** Steps and trust requests use version 2 of the protocol, which has an adapter post the text whole or refuse, report 👎s beside 👍s, add a comment to an open item, and say whether its posts still read as sent. An adapter that only knows version 1 already refuses version 2, and `wf hooks` shows why. Questions stay at version 1, so every existing adapter keeps working.
- **A step's item follows the trust rule on length**: follow-up comments, and if it's still too long, answer it in wf. A gate often carries a diff, and half a diff shouldn't be approvable.
- **Only GitHub's public repositories are checked** for decision 9, each time something is posted, so one made public later is caught too. `public_trust` is the GitHub adapter's own setting.

## Rabbit Holes

- **Hardening the approval.** It's tempting to detect that an agent gave the 👍, add a code, or make `wf trust` refuse agents. The owner settled on the whitelist alone. An agent running as the owner can get around anything on the machine anyway; principals are the real fix.
- **Showing everything a workflow will run.** Scripts, prompts and the programs they call can't be listed completely. Trust covers the workflow's own Ruby today and the request says so. Widening trust is its own pitch.
- **A richer gate page.** Pulling in diffs, test logs or screenshots to make each gate decidable leads to building a review tool. A workflow that wants more on the page says it in its step's prompt, as it can now.
- **Queueing and scheduling refused runs.** Ordering them, or replaying them against a newer checkout, is remote run starting by another name. An approval starts what's waiting, now.
- **Smart diffs.** Comparing against whichever old version gives the smallest change, or explaining the change in words, invites showing the wrong baseline. One baseline, one plain diff.
- **A chat with the gate.** Reading "looks good, ship it" as an approval is the same trap questions avoided. Only a 👍 on an exit counts, or a reaction to "React here".

## No Gos

- Doesn't start any run remotely but those refused, doesn't let a remote person change their requests or inputs, and doesn't let them approve some and not others.
- Doesn't send `blocked`, `stale` or `paused` entries, and doesn't dismiss, resume or stop runs remotely.
- Doesn't send anything when a workflow is edited, or when the TUI's new-run form turns an untrusted workflow away.
- Doesn't make `wf run` wait for an approval.
- Doesn't add any safeguard against a whitelisted login being misused.
- Doesn't take trust back, limit it to a project, or extend it to scripts.
- Doesn't choose hooks per project or per workflow.
- Doesn't report on the started runs in their trust item.
- Doesn't receive webhooks, and doesn't ship an adapter for any other service.

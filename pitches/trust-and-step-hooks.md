---
status: pitched
pitched: 2026-12-11
started: ~
completed: ~
audited: ~
slices: ~
---

# Trust and step hooks: approve a workflow or a gate from where you already work

Inbox hooks took agents' questions to a GitHub issue or a Fizzy card and brought the answers back. This pitch sends the other two things that stop work until the owner comes to the machine: a step waiting for the owner, such as a merge gate, and a workflow wf won't run because nobody has trusted its code. For a team that opts in, the end goal is almost no need to open wf or its TUI at all.

## Problem

**The gate still needs the machine.** Since inbox hooks, an agent's question reaches the owner's phone. The step after it, "deliver it, or send it back?", does not. The owner answers three questions from a phone and then finds the run parked for the night on an approve step that takes one tap.

**A workflow edit stops everything, and nobody is told.** Any change to a workflow makes wf refuse to run it until someone types a trust command with a 64-character digest. Workflows change often while a project settles. When an agent or a teammate starts the run, the refusal lands in their terminal, which the owner may never see. Nothing shows up in the inbox, because there's no run.

**The refused run is forgotten.** Even after trusting the code, someone has to come back and type the same run again.

**Teams can't adopt wf halfway.** A team working in an issue tracker can answer agents there but has to SSH into one machine to approve their work. That machine stays the bottleneck.

## Appetite

One cycle, a large M: about 12 to 14 slices, against 13 for inbox hooks. Steps reuse most of what inbox hooks built, at about 4 slices. Trust requests are the rest: wf has no place to keep a refused run, no record of previously trusted code, and no way to post something too long for one post. The order is steps first, released alone if trust runs over.

What to cut if it's too big, in this order:
1. Trust requests on Fizzy. Steps still go to both services; a trust request goes only to GitHub Issues.
2. The "latest report" on a step's item, which then shows only its question.
3. Follow-up comments: what doesn't fit one post can only be approved in wf. This changes the owner's decision 6, so it's the owner's cut to make.

## Where this sits on the roadmap

- **It continues inbox hooks** (complete, 0.7.0) and reverses three of its No Gos; see below.
- **Not Next #10 (peer to peer), #1 or #2 (signed runner events, principals).** The owner's machine still signs for a whitelisted remote person. This makes that bridge carry more weight, so it makes #2 more pressing.
- **Not starting runs remotely.** The only run a remote person can start is one somebody already tried to start on the machine. Starting new ones is the next pitch in this line, and Next #6 (intake) is its neighbor.
- **Sequencing: `detach`.** The branch that moves a live run into the daemon is about to merge. It changes how runs start, how the log is written, the inbox and the TUI, which this work touches too. Start after it's on master. A detached run's open step must count as the same visit to that step; test that early.

## What this reverses from inbox hooks

| Inbox hooks said | Now |
|---|---|
| Doesn't forward owner steps (`waiting`), and doesn't accept remote answers to them | It does both, for a hook that opts in. `blocked`, `stale` and `paused` entries still stay local |
| A remote identity can't do anything but answer an open question. It can't start runs | It can also answer an owner step, and trust a workflow and start the one run refused for it. It still can't dismiss, resume, stop, or start any other run |
| The only change to an event is `question.answered`'s optional `via` | An owner step's answer gains the same signed `via` |

Everything else there stands: polling only, a hook covers every project, the 👍 is the send button, the event log is the only truth.

## Solution

### Decided by the owner (2026-12-11)

1. **Scope: trust requests and owner steps.** Owner steps are the inbox's `waiting` entries, such as an approve or merge gate. Starting runs remotely comes later.
2. **The whitelist is the only safeguard**, as for questions. The owner chose this, knowing the risk below, over a separate login for wf, a one-time code, or a local approval. The cycle adds no other protection.
3. **A trust request goes out when `wf run` is refused** because the workflow isn't trusted, with or without `--background`. Editing the file sends nothing.
4. **One 👍 approves both.** It trusts exactly the code shown, and wf starts the refused run in the background with its original request and inputs. So the request shows what will run.
5. **Opt-in per hook.** A hook's `sends` setting lists what it sends. Without it, a hook sends only questions, so upgrading changes nothing.
6. **What a trust request shows.** The workflow in full the first time, and after that what changed since the version last trusted. What doesn't fit one post continues in follow-up comments. If it's still too long, the request says so and can only be approved in wf. A request that isn't shown in full can never be approved remotely.
7. **Out of date.** A 👍 on a request whose workflow has changed since does nothing. wf closes it as out of date and sends a new request with the current code. What's approved is always what runs.
8. **Every owner step goes out** through a hook that sends steps, with one comment per exit. No workflow has to change.

### The risk, plainly

A 👍 from a whitelisted login now runs code on the owner's machine, as the owner.

- **An agent can approve itself.** An agent running as the same user, with a whitelisted service login within reach (the same `gh` login, say), can ask wf to run a workflow it just edited and 👍 its own request. It can pass its own merge gate the same way. On the machine itself this is little new: an agent running unconfined as the owner can already run `wf trust`, which refuses nobody.
- **What's new is the reach.** Anyone holding a whitelisted login, from anywhere, can get code onto the machine: a stolen token, a lost phone, an agent in a sandbox that has the login but not the machine, or whoever runs the service.
- **Trust doesn't expire and isn't per project.** Approved code is trusted for every project from then on, and wf has no command to take it back. The scripts and prompt files a workflow uses aren't covered, so the request says so.

The README says this where it explains the setting. The cycle records it in LEAKS:

> **A whitelisted remote login can run code here.** With a hook that sends `trust`, a 👍 from a login on its whitelist trusts a workflow and starts a run; with `steps`, it passes an owner gate. wf checks only the login the service reports. An agent running as the same user with such a login can approve its own request. The owner chose the whitelist alone over a separate login, a one-time code or a local approval (2026-12-11). **Cost later:** high if the login leaks; principals (Next #2) should replace it with the remote person's own signature.

### Turning it on

```toml
[hooks.github]
adapter = "wf-hook-github"
whitelist = ["octocat"]
sends = ["questions", "steps", "trust"]
default_repo = "example/inbox"
```

A hook can leave questions out, for example `sends = ["trust"]`. An unknown word is a config error.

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
wf: or approve it in github: a request is on its way there, and an approved run starts by itself in the background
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

👍 one of the two comments below. Other comments do nothing.
```

```
1. Trust and run
```

```
2. Decline
```

The two comments come last, after any follow-ups, so there's nothing to approve until everything is on the page. The same request refused again doesn't send another. Somebody who trusts the workflow in wf before the pass sends nothing at all.

On a 👍, wf checks that the workflow is still the code shown, trusts it, starts the run, and closes the item saying which run started. From then on that run's questions and steps come through the same hooks.

If the workflow name is mistyped or an input is missing, wf can only find that out after trust, because checking means running the file. The code is then trusted, no run starts, and the closing comment says why.

### What will be posted

Anyone who can read the issue tracker or board can read what's posted there: a workflow's whole source with its prompts, the run's request and its inputs, secrets included. It also goes out in notification emails, which can't be taken back. wf doesn't redact, since a request with something hidden can't be approved. A hook covers every project on the machine, so one client's code can reach another's board if the hook's settings map it there. The README says so beside the setting.

### Wording, for the owner's approval

**Refusal, after today's line.** With a daemon running:
- New: `wf: or approve it in github: a request is on its way there, and an approved run starts by itself in the background`
- Already asked: `wf: or approve it in github: this run is already waiting there, and starts by itself in the background once approved`
- Declined before: `wf: this was declined in github; to run it, trust it here`
- Too many waiting: `wf: not sent to github: 5 requests from this project are already waiting`

Two hooks read `github or fizzy`. With no daemon, the first line ends instead: `...: a request goes there once the daemon runs (wf daemon start)`.

**The trust item.** Title: `Trust and run fix? (acme/storefront)`. Body as above, with these variants:
- First time: `The workflow, in full:`
- Started by an agent in a run: a line `asked by   dev, in run r-77c0`
- Continued: `Continues in the next 2 comments.` and, on each, `Part 2 of 3`
- Too long: `It's too long to show here, so it can't be approved here. Review it in wf, then run: wf trust <digest>`, and no comments to 👍.

**The step item.** Title: the question's first line, as for questions. Body as above. Too long: `This is too long to show here, so it can't be answered here. Answer it in wf: wf answer --run <run> <exits>`.

**Closing a step item**, all approved for inbox hooks and reused as they are:
- `Answered via github (octocat): picked approve.`
- `Answered via fizzy: picked approve.` (answered through another hook, its author left out)
- `Answered in wf.`
- `Closed: the run ended (interrupted) before an answer.`

**Closing a trust item**, new:
- `Approved via github (octocat). Started run r-3f2a.`
- `Approved via fizzy. Started run r-3f2a.` (through another hook)
- `Approved via github (octocat), but the run didn't start: <wf's reason>`
- `Declined via github (octocat). Nothing was trusted or started.`
- `Trusted in wf. This run wasn't started; run it again there.`
- `Out of date: the workflow changed after this was sent. Nothing was trusted or started. A new request follows.`
- `Out of date: the workflow changed after this was sent, to a version you already trust. Nothing was started; run it again in wf.`
- `Expired after 7 days. Nothing was trusted or started.`
- `Closed: the project isn't where it was any more. Nothing was trusted or started.`

### Decided while shaping

Engineering choices, the owner's to overrule:

- **What a request is.** A refused run's workflow name, request, inputs, project directory and exact code. The same five again is the same request; the copy of the code is kept with it.
- **Where it waits.** With wf's own state for the user, not in a run log: it isn't a run and has no run id until it starts. `wf hooks` lists the requests waiting. `wf inbox` and the TUI don't.
- **What's trusted is what was sent, never what's there now.** wf trusts the code it kept, and only if the project's workflow is still that code. If it changes again before the run starts, that run is refused, which makes a new request.
- **An edit alone closes nothing.** An outdated request is replaced when somebody 👍s it or the run is refused again, so editing a workflow doesn't fill the tracker (decision 3).
- **The run starts as if typed at the moment of approval**: same directory, the checkout as it is then, whatever its branch or uncommitted changes. The request names the branch it was asked on.
- **One approval starts one run**, even when two hooks report a 👍 at once or wf is killed halfway. The first completed answer on any hook wins and the other items close.
- **Starting needs the daemon.** Without one, `wf hooks poll` holds an approval, trusting nothing, until the daemon runs.
- **"Last trusted"** is the version this project last ran or trusted. wf keeps a copy of trusted code from now on; the first request after the upgrade falls back on the project's last run, else shows the workflow in full.
- **Where a trust came from** is kept with it: the hook, the person and the item. It's a note, not a signature, as trust has neither today.
- **At most 5 requests wait per project**, so an agent retrying with a new request each time can't flood the tracker.
- **Code is shown as code.** Everything that came from the workflow, the request or the inputs is displayed literally, with invisible characters made visible. Otherwise a comment could hide code from the reader, mention strangers, or pass for wf's own words.
- **Old adapters refuse rather than cut.** Steps and trust requests use version 2 of the protocol, which says an adapter posts the text whole or refuses. An adapter that only knows version 1 already refuses version 2, and `wf hooks` shows why. Questions stay at version 1, so every existing adapter keeps working.
- **A step's item follows the trust rule on length**: follow-up comments, and if it's still too long, answer it in wf. A gate often carries a diff, and half a diff shouldn't be approvable.
- **Expiry, declining and the other open questions** below are written into the wording as recommended, and change with the answers.

## Rabbit Holes

- **Hardening the approval.** It's tempting to detect that an agent gave the 👍, add a code, or make `wf trust` refuse agents. The owner settled on the whitelist alone. An agent running as the owner can get around anything on the machine anyway; principals are the real fix.
- **Showing everything a workflow will run.** Scripts, prompts and the programs they call can't be listed completely. Trust covers the workflow's own Ruby today and the request says so. Widening trust is its own pitch.
- **A richer gate page.** Pulling in diffs, test logs or screenshots to make each gate decidable leads to building a review tool. A workflow that wants more on the page says it in its step's prompt, as it can now.
- **Queueing and scheduling refused runs.** Ordering them, or replaying them against a newer checkout, is remote run starting by another name. An approval starts one run, now.
- **Smart diffs.** Comparing against whichever old version gives the smallest change, or explaining the change in words, invites showing the wrong baseline. One baseline, one plain diff.
- **A chat with the gate.** Reading "looks good, ship it" as an approval is the same trap questions avoided. Only a 👍 on an exit counts.

## No Gos

- Doesn't start any run remotely but the one refused, and doesn't let a remote person change its request or inputs.
- Doesn't send `blocked`, `stale` or `paused` entries, and doesn't dismiss, resume or stop runs remotely.
- Doesn't send anything when a workflow is edited, or when the TUI's new-run form turns an untrusted workflow away.
- Doesn't make `wf run` wait for an approval.
- Doesn't add any safeguard beyond the whitelist.
- Doesn't take trust back, limit it to a project, or extend it to scripts.
- Doesn't choose hooks per project or per workflow.
- Doesn't report on the started run in its trust item.
- Doesn't receive webhooks, and doesn't ship an adapter for any other service.

## Open questions for the owner

Most important first; the recommended option is marked.

1. **Should a trust request ever go to a public GitHub repository?** The whole workflow, the run's request and its inputs would be readable by anyone.
   - **A. No (recommended).** The GitHub adapter refuses a public repository for trust requests, and `wf hooks` says why. Posting private code to the world can't be undone, and the mistake is one wrong line of config.
   - B. Yes, but only with an explicit setting in the hook.
   - C. Yes. The README warns.
2. **Someone who isn't on the whitelist, but can edit issues in the repository, could edit wf's post to hide the dangerous part before you read it. What then?**
   - **A. wf checks at approval that its posts still say what it posted (recommended).** If not, the request closes as out of date and goes out again. It follows from "never approvable when not fully shown", and without it the whitelist isn't really the gate.
   - B. Accept it, and state it as a risk. No extra work; reasonable if only you can write to the repository.
3. **How do you say no?**
   - **A. A second comment, "2. Decline" (recommended).** It closes the request, and that exact run isn't asked again until the code changes. One tap, the same rule as everything else, and it stops an agent that keeps retrying.
   - B. Closing the issue or card yourself counts as no. Natural, but wf today reads nothing from an item but comments and 👍s.
   - C. No way to say no; ignore it and it expires.
4. **Two different runs are refused for the same untrusted code. What goes out?**
   - **A. One request each (recommended).** Each 👍 starts the run it shows; the first also trusts the code, and the others then only start theirs. Simple and nothing is lost, though the code is posted twice.
   - B. One request, and a 👍 starts all of them. Fewer posts, but a run can be added after you've read it.
   - C. Only the first is asked; the second is told to try again later. Fewest posts, and the second run is forgotten again.
5. **You trust the workflow in wf while its request is waiting. Does the refused run start?**
   - **A. No (recommended).** The request closes. You're at the machine and about to type the run again, as everyone does now; starting it too would run it twice.
   - B. Yes, at once.
   - C. The request stays open, and a 👍 still starts the run.
6. **What does a step's item show besides its question?** "Deliver it, or send it back?" can't be decided on its own.
   - **A. The run's request and the latest step's report (recommended).** Usually enough for a yes or no, with no workflow changes.
   - B. Only the question. The least gets posted, and workflows add what's needed to their prompts.
   - C. Every step's latest report. The most complete, and long.
7. **How long can a refused run wait for its 👍?**
   - **A. 7 days, then it closes as expired (recommended).** A 👍 on a forgotten issue shouldn't start something typed a month ago.
   - B. 1 day.
   - C. Until it's answered.
8. **One cycle, or two?**
   - **A. One large cycle, steps first (recommended).** Steps can be released after about 4 slices; if trust runs over, cut from the list under Appetite.
   - B. Two cycles: steps now, trust requests pitched again after. Safer, but a workflow edit still brings you to the machine.

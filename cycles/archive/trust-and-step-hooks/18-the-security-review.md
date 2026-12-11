# 18: the security review

Status: done (2026-12-11), but for the choices put to the owner under Findings.

- **Depends on:** 08 to 16 (and 17 if built), all on `remote-owner-trust`. **Lane:** review. **Blocks:** 19, and the merge of `remote-owner-trust`.
- **Size:** review; fixes are commits of their own.
- **Files:** this file (findings and what became of them), and whatever a fix touches.

**Job:** When trust is about to reach master, the owner knows that the only way to run code through it is the one they accepted, observed via the findings here, each with a test or a reason.

## Who

Two reviewers who built none of it, each given the pitch, PROTOCOL.md and the diff, not this cycle's conclusions: one reading, one attacking with the fake adapter and throwaway services.

## What the owner accepted, so not a finding

A whitelisted login misused, by an agent or a thief. An agent on the machine trusting by itself. A run added after the request was read. Approval reaching another project's runs. Trust being permanent, machine-wide and blind to scripts. Content readable by whoever can read the tracker.

Accepted during the review: a very long line runs off the right edge of its code block, so the owner scrolls sideways before a 👍 (the README says so for steps and for trust requests); and a published Fizzy board isn't checked, as a public GitHub repository is (the README warns plainly, under "Before you turn it on" and under Fizzy).

## What to try

1. **Code other than what was shown runs.** The file swapped between check, trust and start; a symlinked directory or workflow; swapped to other code already trusted; a helper changed; the kept bytes replaced; two checkouts of one project; `WF_EXPECT_DIGEST` leaking into, or forged by, a nested run.
2. **Something isn't shown.** Backtick fences, `<!--`, HTML, very long lines, bidi and zero-width characters, NULs, invalid UTF-8, huge inputs, a file name full of markup; a diff that applies elsewhere than it seems; a comparison with code nobody trusted; a part that failed to post; Fizzy's reformatting.
3. **Text passes for wf's.** A request or input imitating the react comment, a marker, or a closing comment; a marker from somebody else's account; a run's role or id forged through the environment.
4. **Someone off the whitelist approves.** Case and Unicode lookalikes in logins; a renamed or deleted account; reactions on the wrong comment; editing wf's posts, and putting them back, before or after the 👍; moving or transferring the issue; a repository made public.
5. **A 👍 counts where it shouldn't.** Twice, on a later request, after a decline or expiry, after the item closed, on an item too long, from a hook whose `sends` or `whitelist` changed, from a state file restored from a backup.
6. **A step's answer lands elsewhere:** another visit, another run, a run bound to another key.
7. **It can be used to hurt:** flooding the tracker through refusals; filling the disk; a request that crashes the pass for good; wedging the lock; a daemon that starts ten runs at once on boot; secrets in error messages or logs.
8. **Nothing changed for those who didn't opt in:** no file written, no line printed.

## Findings

Each was confirmed with a failing test first, then fixed in a commit of its own on `tsh-secfix`.

1. **A 👍 could start a run its item never showed** (high). The add of a later run failed, was too long, or its result was lost, and a 👍 started it unseen; a post wf had no record of read as fine. Fixed: a 👍 waits (held) while a run that waits isn't on the item and this pass tried to add it; an `added …` or `part …` post wf has no record of is "can't tell", unless it's of a run whose add result was lost and that no longer waits, so a lost result heals on the next pass. Runs refused after the pass's update stay in the accepted window; a 👎 is unaffected. *Put to the owner:* a run whose add is too long for the service (in practice only through a third-party adapter, as wf's split one into ten posts), or whose post was edited after its result was lost, holds the 👍 until the owner trusts or declines in wf, or the request expires; the hook shows `too long to show`.
2. **Flooding the tracker.** Fixed, as the owner decided: at most 10 trust requests sent per project per day (rolling 24 hours), counted by project name over every state root, worktree and clone on the machine, however they ended; several hooks sending one request count once, and a request counts as it's tried, so hooks at once can't pass the limit. Past it a refused run isn't kept and `wf run` says `wf: 10 trust requests were sent for this project in the last day, so this run is not sent. Trust the workflow, then run it again`; one kept before then waits its turn (`not forwarded: … (10 trust requests were sent for this project in the last day)`). This replaces the 10-a-week limit on asking again; the cap of 10 waiting runs per state root stays. Kept code over 256 KB isn't kept (it couldn't run), and code goes once no open request is about it. A run declined in one worktree or clone isn't asked again from another, for the same code, workflow, request and inputs. *Put to the owner:* that holds for refusals; a run moved to a new request when its code changed is still known by its directory, as the pitch's "same run" is.
3. **Paths and a child's output were posted.** Fixed: a closing comment says why a run didn't start in wf's own words only: `wf stopped while it was starting`, `its directory is gone`, `no workflow for its project`, `no workflow :fxi`, `workflow :fix needs --input pr`, `its workflow has changed since`, `it did not start in time`, `the daemon did not answer`, else `its reason stays on the machine, in wf's output`. The full reason is printed where the pass's counts are, in `wf hooks poll` and the daemon's log (`answered 1, closed 1; not started (acme/storefront, fix "x"): …`).
4. **A restored backup.** An old 👍 on a closed item counted again, and restoring only the waiting runs started an approved one again. Fixed: at protocol 2 a poll result names in `closed` the trust items that are closed on the service or carry wf's closing comment, and no answer counts on them (`its item is closed` under ignored). A run started for a waiting one has `waiting: <request id>/<w-n>` in its `run.started`, and Waiting::Start looks in the project's store before starting one: if it's there, it's marked started with that run.
5. **A symlink swap started a run in another project.** Fixed: a run starts only if its directory, followed to where it leads, is still in the request's project, and it starts there; otherwise it's outdated.
6. **A run that did start after a crash was said not to have.** Fixed: a run left `starting`, or whose daemon didn't answer, is looked for by its id (4); if it isn't found it's failed and `unsure`, said as `wf: may have started (…)`, `The run may have started: …` and `- may have started: …` in a closing comment, and `one may have started: …` in the TUI.
7. **A damaged file of waiting runs read as empty.** Fixed: the change that would write it anew first keeps a copy, `requests.json.damaged-<time>`, also when only some requests can't be read; `wf hooks` lists each until the owner deletes it: `wf: ~/.local/state/wf/waiting/requests.json.damaged-… is damaged, so the runs it kept wait no more; delete it once you have looked`.
8. **An older daemon ignored the digest.** Fixed: waiting runs start through a new daemon op, `start_waiting`, which requires the digest and the waiting run's id; an older daemon answers `unknown op`, nothing starts, and `wf trust` says `wf: 1 waiting run starts once the daemon is restarted, as it is an older wf (wf daemon restart)` (the TUI: `trusted; 1 run starts once the daemon is restarted`).
9. **Posted text showed in the process list.** Fixed: the GitHub adapter gives bodies to `gh` with `--body-file -`, the Fizzy adapter to `fizzy` with `--body_file` and `--description_file` on `/dev/stdin` (checked against a local fake of Fizzy's API, which got the same requests as with `--body`). Titles stay on the command line.
10. **A run typed by hand came off the list before it started.** Fixed: it's marked `starting` until its `run.started` is written, then withdrawn; if it fails before that it's waiting again.
11. **A third-party adapter could leave a part unchecked.** Fixed: a version 2 forward or add result for a trust item says how many posts the body took (`parts`), and `posts` must name each (`item`, `part 2`… and `react`; `added w-2`, `added w-2 part 2`…), or nothing on the item can be approved. PROTOCOL.md says so; this changes protocol 2, so an adapter written to it before now leaves its items unapprovable.
12. **Published Fizzy boards.** Not checked, as the owner decided; the README warns (see above).

## Done when

Both reviews are in, every finding is fixed with a test or explained here, anything that widens what the owner accepted has been put to them, and `rake test` passes.

## Deployment

Not applicable.

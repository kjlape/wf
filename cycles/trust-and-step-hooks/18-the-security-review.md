# 18: the security review

Status: not started.

- **Depends on:** 08 to 16 (and 17 if built), all on `remote-owner-trust`. **Lane:** review. **Blocks:** 19, and the merge of `remote-owner-trust`.
- **Size:** review; fixes are commits of their own.
- **Files:** this file (findings and what became of them), and whatever a fix touches.

**Job:** When trust is about to reach master, the owner knows that the only way to run code through it is the one they accepted, observed via the findings here, each with a test or a reason.

## Who

Two reviewers who built none of it, each given the pitch, PROTOCOL.md and the diff, not this cycle's conclusions: one reading, one attacking with the fake adapter and throwaway services.

## What the owner accepted, so not a finding

A whitelisted login misused, by an agent or a thief. An agent on the machine trusting by itself. A run added after the request was read. Approval reaching another project's runs. Trust being permanent, machine-wide and blind to scripts. Content readable by whoever can read the tracker.

## What to try

1. **Code other than what was shown runs.** The file swapped between check, trust and start; a symlinked directory or workflow; swapped to other code already trusted; a helper changed; the kept bytes replaced; two checkouts of one project; `WF_EXPECT_DIGEST` leaking into, or forged by, a nested run.
2. **Something isn't shown.** Backtick fences, `<!--`, HTML, very long lines, bidi and zero-width characters, NULs, invalid UTF-8, huge inputs, a file name full of markup; a diff that applies elsewhere than it seems; a comparison with code nobody trusted; a part that failed to post; Fizzy's reformatting.
3. **Text passes for wf's.** A request or input imitating the react comment, a marker, or a closing comment; a marker from somebody else's account; a run's role or id forged through the environment.
4. **Someone off the whitelist approves.** Case and Unicode lookalikes in logins; a renamed or deleted account; reactions on the wrong comment; editing wf's posts, and putting them back, before or after the 👍; moving or transferring the issue; a repository made public.
5. **A 👍 counts where it shouldn't.** Twice, on a later request, after a decline or expiry, after the item closed, on an item too long, from a hook whose `sends` or `whitelist` changed, from a state file restored from a backup.
6. **A step's answer lands elsewhere:** another visit, another run, a run bound to another key.
7. **It can be used to hurt:** flooding the tracker through refusals; filling the disk; a request that crashes the pass for good; wedging the lock; a daemon that starts ten runs at once on boot; secrets in error messages or logs.
8. **Nothing changed for those who didn't opt in:** no file written, no line printed.

## Done when

Both reviews are in, every finding is fixed with a test or explained here, anything that widens what the owner accepted has been put to them, and `rake test` passes.

## Deployment

Not applicable.

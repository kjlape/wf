# 19: a real trust request from a phone (release checkpoint)

Status: passed, 2026-12-11, on the owner's machine with an isolated wf, against a private test repository and a test board. Steps 2 to 4: two refused runs in one request, a third added as its own comment, a repeat sent nothing; a 👍 started r-2de9, r-0071 and r-eef8. Step 5: a 👎 declined it, and the run typed again was turned away. Step 6: out of date, a new request. Step 7: an edited issue closed as edited, a new request, declined. Step 8: trusted in wf, r-2bc6 started by itself; typed again, turned away once. Step 9: the hook pointed at a public repository, with gh limited to reads, refused before any write. Step 10: a 👍 on Fizzy started r-64c4 and r-8464.

- **Depends on:** 18. **Lane:** owner.
- **Size:** owner (no code). **Axis:** real use.
- **Files:** this file only (the result and the run ids go in its Status line).

**Job:** When a workflow changed and a run was refused, the owner reads the change on their phone, 👍s it, and finds the run going, observed via the run's log.

## Before the owner's try (the builder)

Merge `remote-owner-trust` into `remote-owner`; `rake test` and `rake smoke:hooks` pass; the README's section on trust requests states the risk.

## Steps (the owner)

1. Add `"trust"` to a hook's `sends`, on a **private** repository; `wf daemon restart`.
2. Change a workflow harmlessly and run it: the new line, and within a minute an issue. Read it on a phone: is the change readable, whole, and clear about what will run?
3. Run it again with another request: an "Also waiting" comment. Once more with the same: nothing.
4. 👍 "React here". Both runs start; the issue says which. `wf trust` was never typed.
5. Change it again, run it, 👎: declined; run it again, and wf says so.
6. Change it, run it, change it once more, then 👍: out of date, and a new issue.
7. Change it, run it, edit wf's issue text, then 👍: edited, and a new issue. 👎 that.
8. Change it, run it, `wf trust` it: it starts by itself. Type the run again out of habit: turned away once.
9. Point the hook at a public repository: `wf hooks` says why nothing is sent.
10. If 17 was built, steps 2 to 4 on Fizzy.

## Done when

Steps 1 to 9 (and 10) pass, with the run ids here. **Then offer the owner the release** (0.10.0, trust requests).

## Deployment

A minor release. No `skill/wf-migrate` page: workflows don't change. Rolling back: take `trust` out of `sends`; waiting runs then start only if the code is trusted in wf, within their 7 days.

---
status: pitched
pitched: 2026-12-17
approved: ~ (open questions answered 2026-12-17; build later)
started: ~
completed: ~
audited: ~
slices: ~
---

# Signed runner events: every event in a run's log is sealed and chained

A run's log is the proof of what happened in it: who decided each step, what was sent, what came back. Today only the owner's own answers are signed. Everything else in the log, which is most of it, can be edited, removed or added by anything that can write the file, and nobody would see it. This pitch makes the whole log tamper-evident, and moves the owner's signature off the store's bookkeeping, which is the first piece peer to peer needs (ROADMAP Next #1; LEAKS §17).

## Problem

**Anyone who can write the log can move a run.** The events the runner writes (a step entered, a script's result, a run ended) carry no signature. A line appended to the log by hand, by a script or by a confused agent is read exactly like one wf wrote. wf already refuses the worst cases (a forged script result can't answer an agent's or the owner's step, and a second owner key can't be bound), but a forged end of the run, a step entered out of order or an agent's report written straight into the file still count.

**Edits and gaps leave no trace.** Deleting a line from the middle of a log, changing a payload, or cutting the tail off after the fact produces a log that reads as complete. `wf show` and the TUI show whatever is there. The owner can't tell a log wf wrote from one that was changed later, in a backup or a copy.

**The owner's signature is tied to one machine's ordering.** An owner answer is signed together with the position the store gives it in the log, so it can only be signed at the moment of writing, on the machine that holds the log. An answer can't be signed on one device and placed in a log on another, so remote answers (peer to peer, stage b) can't be built on it.

**Nothing says "this log is fine".** There is no way to check a run's log, and nothing that would check one copied from another machine.

## Appetite

One cycle (M). The scope is run logs: every event a wf process appends is sealed by the machine it was written on and chained to the one before it; the owner signs what they saw rather than where the store put it; wf checks logs as it reads them and says plainly when one is broken; old logs keep reading as they do today. A roster of machines and people is Principals (Next #2), and sending logs between machines is peer to peer.

## Solution

### 1. Each machine has a node key, made for it

The first time wf appends an event on a machine, it makes that machine's node key, stored beside the owner key with the same care. The owner doesn't run a command for it. Unlike the owner key, which stands for a person, it stands for "wf on this machine".

```
$ wf where
...
node:   7c1e09a2b44f30d1 (this machine)
owner:  3fa2c1d07e9b6a54
```

### 2. Every event is sealed and chained

Every event appended to a run's log, whoever its author is (the runner, the daemon, `wf post` from an agent, `wf answer`, a hook's answer, `wf clean`), carries:
- the hash of the event before it, so a removed, reordered or edited event breaks the chain at that point;
- the node key's signature over the whole event, chain included.

The run's first event names the node key that seals it. An event's author still says who it claims to be: sealing says *which wf wrote it and that it hasn't changed since*, not that an agent is who it says. wf's rules about which author may do what are unchanged.

### 3. The owner signs what they saw, not where it lands

An owner answer, reply, dismissal or trust is signed over the run, what it says, and the last event the owner saw when deciding. It no longer covers the position the store gives it. The store places it, and the node seals it with the chain like any other event.

So the same signed answer is valid wherever it lands, as long as it lands in that run after the event the owner saw. That is what lets a later cycle carry an answer signed on a phone to the machine that holds the run. Answers given today in wf, in the TUI and through hooks look the same to the owner.

### 4. wf checks every log it reads

Every command that reads a run (`wf show`, `wf inbox`, `wf status`, the TUI, `wf resume`, the daemon's recovery, the runner itself) checks the log as it reads it. A log that checks out looks as it does today. A broken one is shown as broken, at the first bad event, and nothing from that event on counts:

```
$ wf show r-4f2a
run r-4f2a  fix  BROKEN LOG
log:  broken at #57 (step.reported by runner): its seal doesn't match, so it was changed after wf wrote it
      #1 to #56 check out; nothing from #57 on counts
...
```

A run with a broken log is not carried on: its runner stops at the next step boundary, `wf resume` and the daemon's recovery refuse it, and the inbox lists it as broken. The owner can read it, dismiss it, or clean it with `wf clean --force`. A torn last line from a crash or a power cut is not a break: it was never written, as today.

### 5. `wf verify` checks a run on demand

```
$ wf verify r-4f2a
r-4f2a: 212 events, chained, sealed by node 7c1e09a2b44f30d1 (this machine)
        owner answers: 4, signed by 3fa2c1d07e9b6a54
$ echo $?
0

$ wf verify r-91c0
r-91c0: broken at #31: event #30 is missing (#31 follows #29)
$ echo $?
1

$ wf verify r-0b7d
r-0b7d: 88 events, chained, sealed by node 52aa71c0e3d94b18 (not this machine)
```

A log sealed by a node key this machine doesn't know verifies as consistent and names that key. Whether to trust that machine is a question for Principals. `wf verify` with no run checks every run in the project.

### 6. Old logs read as they do today

A log written before this change has no seals. It reads as it does today, and `wf show` and `wf verify` say so (`unsealed: written before wf 0.14`). Old owner signatures still check as they did. A run that was live across the upgrade goes on: from its first sealed event, every later event must be sealed and chained, and an unsealed event after a sealed one is a break.

## Rabbit Holes

- **Making the node key unreadable to agents.** An agent running as the same Unix user can read the node key and the owner key, and then forge sealed events. Keeping keys from such an agent is a job for the harness (deny the key path), a hardware key or a separate user, not for this cycle. The README says what sealing does and doesn't stop.
- **Signing agents' events with keys of their own.** Agents have no keys. Giving each a key means handing out and revoking keys, which belongs to Principals. Until then, the seal says which wf wrote an agent's event, and the author rules say what an agent may do.
- **Trust for the scripts a workflow runs** (brief §16). It's tempting to add here, since it is also about proof, but it's about code, not the log. It gets its own pitch if it is still wanted.
- **Repairing a broken log.** Cutting a log back to its last good event, or accepting a break, looks helpful, but it changes what the log claims happened. A broken run is read, dismissed or cleaned; it is never mended.
- **A machine-wide chain or a transparency log.** Chaining runs into each other, or publishing heads somewhere, would show a whole run deleted. That threat is real, but it is peer to peer's (other copies), not this cycle's.

## No Gos

- Doesn't stop an agent or person who can read this machine's keys from writing a log that checks out.
- Doesn't say whether another machine's key is to be trusted; logs from other machines verify as consistent only.
- Doesn't send logs between machines, or accept answers signed on another device.
- Doesn't add a second person or role, or keys for agents.
- Doesn't change who may do what in a run (the author rules), the event types, or what the owner types to answer.
- Doesn't seal anything but run logs: the trust store, hooks' state and waiting runs are unchanged.
- Doesn't repair, re-seal or migrate old logs.

## Owner's decisions

The owner took every proposed answer on 2026-12-17.

1. **A broken log stops the run** (§4) rather than only being flagged while the run goes on. Decided: stop it, since carrying on would be building on events that don't count.
2. **The node key is made automatically** (§1), not by a `wf node init` like `wf owner init`. Decided: automatic, since every machine running wf needs one and there's no decision to make.
3. **An owner answer that lands after events the owner didn't see** (§3) is still accepted if what it answers is still open, as `wf answer` is today. `wf reply`'s refusal when the log has moved stays as it is. Decided: yes.
4. **No going back.** Released as 0.14.0. Workflows don't change, but an older wf reading a log written by 0.14 can't check the owner's new signatures, so to it every new owner answer would look unsigned and its runs would wait forever. Decided: a wf-migrate note says so, and downgrading past 0.14 isn't supported.

# 04: a cycle run that stays small

Status: done (r-cc68, a one-slice `wf run gated`, not the two-slice cycle run of check 2: prompt bytes dev 873 then 95 (a reminder), reviewer 2,442, owner 41 then 8,234 (the gate prompt); r-2d68's last agent prompt was 25,161).

## Goal

The dogfood workflow uses what 01 to 03 built, and a real cycle run shows it worked. r-2d68's last agent prompt was 25,161 bytes. This one's should be no bigger than its first slice's prompts.

## The run

```sh
wf run gated "Build cycles/prompt-shaping/04-a-cycle-run-that-stays-small.md. Read cycles/prompt-shaping/00-overview.md first."
```

`bin/deliver` refuses it, since it touches `workflow.rb`, and the gate step asks the owner (merge or stop).

## Behavior

`workflow.rb` changes, and nothing else does:
- **`fix` and `gated`:** `review` shows `[build]`. `build` shows the results that sent it back, and nothing on the first round: the last `review` when it asked for changes, the last `verify` when it failed, the owner's `unblock` or `approve` text, a `behind:` delivery. They are kept in a local that each `next` sets.
- **`cycle`:** `review_N` shows `[build]`. `build_N` shows only what sent it back, as above, plus the `checkpoint_N` or `question_N` text when the owner wrote one. A passing `verify_N`, every `pick_N` and every `deliver_N` go nowhere.
- The comment block at the top of `cycle` says what each step is shown.

## Checks, by the owner

1. Merge the gate change.
2. Run a two-slice cycle that needs real work (the next roadmap cycle's first two slices, or two small slices written for this check) with `bin/cycle run all`.
3. Measure the agent prompts with the same script as r-2d68's numbers (each `turn.started` prompt's blob size). Pass: the last dev and reviewer prompts are no bigger than slice 1's. Note the numbers in this file's `Status:` line.
4. Read one rebuilt `build_N` prompt (after `changes` or a failed `verify_N`) in the TUI (`ctrl-o`), and check that it has what dev needs to fix it, and nothing else.

## Done when

The gate change is merged, a real cycle run's prompts stay flat, and the numbers are in the `Status:` line.

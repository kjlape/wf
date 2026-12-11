# 11: a failing hook shows in wf hooks and daemon status

Status: not started.

- **Depends on:** 02 (the state file's health fields). **Parallel with:** 03, 05, 07, 09, 10, 12 (wave 2). **Lane:** F (surfacing).
- **Size:** S, est ~75 LOC (bottom-up ~50 × 1.5: `wf hooks` columns ~30, `wf daemon status` lines ~20; analogue: daemon 01's status). **Axis:** entry method (the CLI's views of hook health).
- **Files:** `lib/wf/hooks/command.rb` (the listing), `lib/wf/daemon/commands/status.rb` (`print`), README (its subsection). Tests: `test/hooks_command_test.rb`, `test/daemon_cli_test.rb`.

**Job:** When a hook is failing, so questions silently aren't reaching the owner, the owner sees it as soon as they check wf, observed via `wf hooks` and `wf daemon status` printing `failing since 10:42: fizzy: not authenticated`.

## Goal

Pitch decision 15's CLI half. Both read the hook state files directly, so they work with or without the daemon.

## Behavior

- **`wf hooks`** per hook, after 01's columns: `ok` / `failing since <time>: <error>` / `never polled`; `<n> open` (items without `closed_at`), and `<n> held` when any item holds a `pending` answer for a run that isn't live (03); `last poll <ago>`; and, when the state has ignored replies, a second line `  ignored: octocat on r-3f2a@acme/storefront (not on the whitelist), 4m ago` for the last three. The pitch's example output:
  ```
  github  wf-hook-github  ok      2 open, last poll 12s ago
  fizzy   wf-hook-fizzy   failing since 10:42: fizzy: not authenticated
  ```
  Exit 0 when every hook is ok or never polled, 1 when any is failing.
- **Not forwarded** (owner decision, 02b): a hook whose state has `not_forwarded` (`{key => reason}`) is still `ok`, and the exit status ignores it; it gets a second line, like ignored replies, `  not forwarded: r-3f2a@acme/storefront (no repo for acme/storefront)`, one per key, the first three, as for ignored replies. Only `error` (set when the hook could not run: adapter missing, crash, timeout, bad output, a refused `poll` or `close`) makes a hook failing.
- **`wf daemon status`**: after the `herdr` line, `hooks     github ok, fizzy failing since 10:42` (one line; `none` without hooks; a hook with only `not_forwarded` entries is `ok`). Details stay in `wf hooks` and the daemon log.
- A missing or unreadable state file is `never polled`, not an error.

## Tests

`test/hooks_command_test.rb` with written state files: ok, failing, never polled, open counts, ignored lines, not-forwarded lines on an `ok` hook (exit 0), exit codes. `test/daemon_cli_test.rb`: the `hooks` line, with and without hooks.

## Done when

With one hook's state recording a failure, `wf hooks` prints `failing since <time>: <error>` and exits 1 and `wf daemon status` shows `hooks     … failing since …`, and `rake test` passes.

## Deployment

Not applicable: a local CLI change.

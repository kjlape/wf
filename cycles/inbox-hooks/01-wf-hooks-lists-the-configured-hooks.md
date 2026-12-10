# 01: wf hooks lists the configured hooks

Status: not started.

- **Depends on:** none. **Parallel with:** 04 (wave 0). **Lane:** A (core loop).
- **Size:** M, est ~170 LOC (bottom-up ~115 × 1.5: config ~40, `Hooks` and resolution ~15, `wf hooks` listing ~30, adapter helper ~30; analogue: daemon 03, config reads a daemon section). **Axis:** entry method (the CLI surface and the written protocol, before any adapter is called).
- **Files:** `lib/wf/config.rb` (`KEYS`, `SECTION`, `parse`, `section_value`, `initialize`, new `hooks`), new `lib/wf/hooks.rb` (`Hooks::Hook`, `Hooks.resolve`), new `lib/wf/hooks/command.rb`, `lib/wf/cli.rb` (dispatch `hooks`, USAGE), `wf.gemspec` (`adapters/**/*`), new `adapters/PROTOCOL.md`, new `adapters/lib/wf_hook.rb`, new `test/fixtures/wf-hook-fake`, README (new `## Inbox hooks` section). Tests: `test/config_test.rb`, new `test/hooks_command_test.rb`, new `test/wf_hook_helper_test.rb`.
- **Decided before this slice starts** (overview P2, P6, P7, P9; owner answer O3).

**Job:** When the owner adds `[hooks.github]` to `config.toml`, they can see wf read it and find (or not find) its adapter, observed via `wf hooks`. When a builder starts lane C or D, the protocol they code against is written down in `adapters/PROTOCOL.md`, with a fake adapter that speaks it.

## Goal

The pitch's decisions 5, 6 and 17 made concrete: the config shape, the protocol on paper, and the helper every adapter shares, so the core lane and both adapter lanes can start the moment this merges.

## Behavior

- **Config.** `[hooks.<name>]` (name: `[a-z][a-z0-9_-]*`) and one level of sub-table `[hooks.<name>.<sub>]` whose keys may be quoted strings (`"acme/storefront" = "example/inbox"`). In a hook table `adapter` (string) and `whitelist` (non-empty string list) are required; every other key, and each sub-table, is the adapter's settings, kept as read (strings, string lists, a hash of strings). Refused, naming the line: a hook without `adapter` or `whitelist`, an empty `whitelist`, `[hooks]` alone, a sub-table of an unknown hook, a sub-sub-table, a quoted key outside a hook's sub-table. Every existing config file reads exactly as before.
- **`Config#hooks`** returns `[Hooks::Hook(name, adapter, whitelist, settings)]` in file order, `[]` without any.
- **`Hooks.resolve(adapter, env)`**: an absolute path if it is one and executable; else the first executable `adapter` on `env["PATH"]`; else wf's own `adapters/*/<adapter>` (relative to the installed gem); else nil (P7).
- **`wf hooks`** lists each hook: name, adapter, and where it resolved (`~/…` via `Config.tilde`) or `adapter not found on PATH`. No hooks: `wf: no hooks configured in ~/.config/wf/config.toml` and the README pointer, exit 0. A config error prints it and exits 1. (02 adds `wf hooks poll`; 11 adds health columns.)
- **`adapters/PROTOCOL.md`**: the verbs, request and result shapes and failure rules of overview P1 and P2; how the key appears (P3) and that an adapter must embed it in the remote item and, given a `forward` whose key already has an item, return that item rather than make another; the signal kinds (`comment` and `thumbs_up`, P1) and that an adapter reports every comment and every 👍, never filtering by the whitelist or deciding an answer; that every comment wf posts carries a marker (`wf:option N`, `wf:closed`) so wf's comments are told from the owner's by marker, never by author; an example request and result for each verb.
- **`adapters/lib/wf_hook.rb`**: `WfHook.run(handlers)` reads stdin as JSON, refuses an unknown `protocol` or `verb` with `{error}`, calls the handler, writes its result as one JSON line, and turns an exception into `{error: message}` with exit 1. Also `WfHook.sh(*argv)` (run a CLI, raise with its stderr on failure, return stdout) for the adapters to wrap `gh` and `fizzy`.
- **`test/fixtures/wf-hook-fake`**: a Ruby adapter on `WfHook.run` that appends every request to `$WF_HOOK_FAKE_LOG` (JSON lines) and answers from `$WF_HOOK_FAKE_SCRIPT` (a JSON file: per verb, the result to return, or `{error}`, or `{"exit": 3}`). Later slices' core tests use it.
- **Gem:** `wf.gemspec` adds `adapters/**/*` to `files`.
- README: a `## Inbox hooks` section with the config example and `wf hooks`, and empty subsection headings later slices fill.

## Tests

- `test/config_test.rb`: a hook table with sub-table read into `Config#hooks`; each refusal names its line; an existing daemon-only config unchanged.
- `test/hooks_command_test.rb`: `wf hooks` with no hooks, with a hook resolved on PATH, with one resolved to the bundled dir (a temp `adapters/` passed in), with one not found; a config error exits 1.
- `test/wf_hook_helper_test.rb`: the fake adapter run as a process: a known verb answers from the script; an unknown verb and an unknown protocol answer `{error}`; a raising handler exits 1 with `{error}`.

## Done when

`wf hooks` prints `github  wf-hook-github  ~/…/wf-hook-github` for a configured hook whose adapter is on PATH and `adapter not found on PATH` for one that isn't, `adapters/PROTOCOL.md` describes all three verbs, the fake adapter passes its tests, and `rake test` passes.

## Deployment

Not applicable: a local CLI change. A config without hooks reads as before; nothing runs an adapter yet.

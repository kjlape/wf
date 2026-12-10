# 01: wf hooks lists the configured hooks

Status: done (2026-12-10). `rake test`: 1251 runs, 0 failures (1225 before; run with a UTF-8 locale: under `LC_ALL=C` one TUI input test errors on this branch, fixed on master by 991442a). Choices made while building are under "Decisions (made while building)" below.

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

## Decisions (made while building)

- **Size:** 272 non-test lines added, 24 removed (`lib/`, `adapters/lib/`, `wf.gemspec`), against ~170 estimated: the config refusals and the helper's error paths took more than the bottom-up allowed.
- **Config refusals, each naming its line** (`wf: <path>:<n>: ...`): `[hooks.github] has no adapter` / `has no whitelist` (the header's line, checked after the whole file is read, adapter first); `whitelist must be a non-empty list of strings` (also for a string); `adapter must be a string` (also for `""` or a list); `[hooks] needs a name: [hooks.<name>]`; `hook name GitHub must match [a-z][a-z0-9_-]*`; `[hooks.gitlab.repos] is under no [hooks.gitlab] above it` (a sub-table must come after its hook's table); `[hooks.github.repos.more] nests too deep (one level under a hook)`; `a quoted key is read only in a hook's sub-table, such as [hooks.<name>.repos]`; `[hooks.github.whitelist]: adapter and whitelist are wf's keys, not tables`; `[hooks.github] appears twice`, and the same for a sub-table or a sub-table whose name is already a key of the hook.
- **A sub-table holds only strings** (`a hook's sub-table holds only strings`): the slice's "a hash of strings". Allowing lists there later breaks no config.
- **The unknown-section message** now lists `hooks.<name>` too: `unknown section [daemond] (known: daemon, hooks.<name>)`. Dotted headers outside `hooks` (`[daemon.x]`) are an unknown section.
- **Header and key syntax:** dots in a header may have spaces (`[ hooks . fizzy ]`, as `[ daemon ]` already could); quoted header parts (`[hooks."a b"]`) are not read. Duplicate keys inside a table are not refused, as before (the last wins).
- **`Hooks.resolve`:** an absolute path is used only if it is an executable file; a relative name with a slash resolves to nothing; bundled directories are searched in name order; a non-executable or a directory of that name is skipped. Not found always prints `adapter not found on PATH`, as the slice says, even for an absolute path.
- **`wf hooks`:** columns padded to the widest name and adapter, two spaces apart; with no hooks, two lines on stdout, `wf: no hooks configured in <config>` and `wf: to add one, see "Inbox hooks" in wf's README`, exit 0; any argument is a usage error (64) until 02 adds `poll`. The CLI takes `hooks_bundled:` so tests point it at a temp `adapters/`.
- **The helper's exit codes:** a refused protocol or verb answers `{error}` with exit 0 (the adapter ran and said no); an exception, a request that is not a JSON object, or a handler result that is not a Hash answers `{error}` with exit 1 and the message on stderr, so wf's "stderr's last line" has it. `WfHook.sh(*argv, input: nil)` raises `<cmd>: exit <n>: <stderr's last line>`, or `<cmd>: not found`.
- **The fake adapter** answers harmlessly when a verb is not scripted (forward `{ref: "fake:<key>", url: "https://example.invalid/fake/<key>"}`, poll `{signals: []}`, close `{}`), so 02's tests need not script poll and close once 03 and 05 add them. Besides a result or `{error}`, an entry may be `{exit: N}`, `{raw: "text"}`, `{raise: "why"}`, optionally with `stderr` and `sleep` (for 02's timeout test). The script is read on every call; refused requests are not logged.
- **Protocol details the slice left open,** now in `adapters/PROTOCOL.md`: a signal's `id` and `comment_id` are strings; `url` on a comment falls back to the item's; a 👍 on the item itself is not reported; `poll` reports every signal as it is now on every call, not only new ones; `close` on an already closed item is not an error, and a retried `close` may skip a second `wf:closed` comment; the key marker's text is `wf:key <key>`; `outcome.kind` is informative and adapters post `text`; unknown request and result fields are ignored.
- **Not done, outside this slice's files:** `bin/install`'s `+dirty` check lists `lib exe skill wf.gemspec`, not `adapters`, so an install from a checkout with uncommitted adapter changes is not labelled dirty. It is in `bin/`, the delivery gate; left for the owner.

## Deployment

Not applicable: a local CLI change. A config without hooks reads as before; nothing runs an adapter yet.

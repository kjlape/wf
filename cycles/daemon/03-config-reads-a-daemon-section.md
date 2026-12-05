# 03: config reads a daemon section

Status: not started.

- **Depends on:** none. **Parallel with:** 01, 02, 04 (wave 0).
- **Size:** S, est ~50 LOC (bottom-up ~35 × 1.5). **Axis:** business rule (a config value).
- **Files:** `lib/wf/config.rb` only.

**Job:** When the owner sets `[daemon] stop_timeout = "15m"` in `~/.config/wf/config.toml`, wf reads it (and still refuses anything it doesn't know, by line), observed via `Config.load(env).daemon_stop_timeout` returning 900 and a malformed line's error.

## Goal

Overview D8. The small parser (`lib/wf/config.rb:198`) reads only top-level `key = "string"` lines today, and every command fails on a line it can't read (`lib/wf/cli.rb:91`), so the section has to be readable before anyone is told to write it.

## Behavior

- A line `[name]` starts a section; keys after it belong to it. Known keys per section: top level `workflow_repos`; `daemon` → `stop_timeout`. An unknown section: `wf: <path>:<n>: unknown section [<name>] (known: daemon)`. An unknown key names its section's known keys. A key before any section is top level, as today.
- `stop_timeout` is a string: `"none"` or `<n>s|m|h` (integer n ≥ 1). Anything else: `wf: <path>:<n>: stop_timeout must be "none" or a duration like "15m"`.
- `Config.duration(text)` → seconds or nil for `"none"`; raises `Config::Error` otherwise. It is the one parser; 09 uses it for `--timeout`.
- `Config#daemon_stop_timeout` → seconds or nil (default nil: no limit).
- A config without a `[daemon]` section reads exactly as today.

## Tests

- `test/config_test.rb` (new or the existing config tests' file): a file with `workflow_repos` then `[daemon]` and `stop_timeout = "15m"` reads both; `"none"` and absent give nil; `"2h"`, `"90s"`; `"15 minutes"`, `15`, `[daemond]`, and an unknown key under `[daemon]` are each refused naming the line; `Config.duration` on its own.
- `rake test` passes.

## Done when

`Config.load` on a file with `[daemon]\nstop_timeout = "15m"` returns `daemon_stop_timeout == 900`, refuses an unknown section by line, and `rake test` passes.

## Deployment

Not applicable: no existing config changes meaning.

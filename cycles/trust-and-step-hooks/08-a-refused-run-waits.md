# 08: a refused run waits for its workflow to be trusted

Status: done.

- **Depends on:** 02. **Parallel with:** 04, 05, 06. **Lane:** F (waiting runs). **Merges into:** `remote-owner-trust`.
- **Size:** M, est ~180 LOC (bottom-up ~120 × 1.5: the store ~75, the CLI ~40, `Untrusted` ~5). **Axis:** workflow step. Past 135 bottom-up, split the CLI's wording off.
- **Files:** new `lib/wf/waiting.rb`, `lib/wf/trust.rb` (`Loader::Untrusted` carries its bundle), `lib/wf/cli.rb` (`run`), `lib/wf/config.rb` (the word `trust`), `lib/wf.rb` (require), README (`### Trust requests`). Tests: new `test/waiting_test.rb`, new `test/waiting_cli_test.rb`, `test/config_test.rb`.

**Job:** When a run is refused because its workflow isn't trusted, whoever typed it is told it will start by itself once it's trusted, and wf keeps it, observed via the new line on stderr.

## Behavior

- **Only when** a hook's `sends` has `trust` and there is an owner key (without one no hook runs). Otherwise `wf run` writes nothing and says exactly today's line. A config that can't be read is treated as having no hooks here; the refusal still shows.
- **Where:** `CLI#run`'s own rescue of `Loader::Untrusted` (`cli.rb:221`, `:254`), which covers foreground, `--background` and the daemon's child alike. Not `wf resume`, and not the TUI's form (pitch, No Gos). Exit status stays 1. The project is noted (`Projects#note`), since a project never run isn't listed yet.
- **What's kept,** in `$XDG_STATE_HOME/wf/waiting/`, mode 0700, under one flock, written atomically:
  - a **request** per state root and digest: `id` (`trust-<4 hex>`), `root`, `project`, `digest`, `opened_at`, `sent_at`, how it ended and when;
  - a **run** in it: `id` (`w-<n>`), `dir`, `workflow`, `request`, `inputs`, `branch`, `asked_by` (`{role, run}` from `WF_ROLE` and `WF_RUN`, shown, never trusted), `at`, and its state: `waiting`, then `starting`, `started` (`run`), `failed` (`why`), `declined`, `expired`, `withdrawn` or `outdated`;
  - the **bundle's bytes**, by digest, checked against it whenever they're read.
  Ended requests are kept 7 days, so a run declined isn't asked about again, then removed with any bundle none refers to.
- **The same run** is the same `dir`, `workflow`, `request` and `inputs` (and so, under a request, the same code).
- **At most 10** runs waiting per project. A request and inputs over 20,000 characters together aren't kept.
- **Any error keeping it** prints today's refusal alone: keeping a run never hides why it was refused.

After today's line, one of (approved; `github` is the trust hooks' names, `github or fizzy`, `github, fizzy or work`):
- `wf: or approve it in github, where a request is on its way. Either way, this run then starts by itself in the background`
- `wf: or approve it in github, where this run is being added to the waiting request. Either way, it then starts by itself in the background`
- `wf: this run is already waiting for that; it starts by itself in the background once the workflow is trusted, here or in github`
- `wf: this run was declined in github. To run it, trust the workflow, then run it again`
- `wf: 10 runs are already waiting for this workflow to be trusted, so this one is not added. Run it again once it is`
- `wf: this run's request is too long to show in github, so it is not waiting there. Trust the workflow, then run it again`
- and, with no daemon: `wf: the daemon is not running, and nothing is sent or started until it is: wf daemon start`

## Tests first

- `test/waiting_test.rb`: `test_a_run_waits_under_its_projects_request_for_that_code`, `test_the_same_run_waits_once`, `test_a_different_request_input_or_directory_is_another_run`, `test_two_projects_with_the_same_code_have_a_request_each`, `test_the_bundle_comes_back_byte_for_byte_or_not_at_all`, `test_the_eleventh_run_is_not_kept`, `test_two_processes_adding_at_once_keep_both`, `test_a_declined_run_is_remembered_until_its_code_changes`, `test_an_unreadable_file_reads_empty`.
- `test/waiting_cli_test.rb`: `test_without_a_trust_hook_the_refusal_is_todays_and_nothing_is_written`, `test_a_refused_run_is_kept_and_says_so_in_the_foreground_and_the_background`, then one per line above, `test_a_run_an_agent_asked_for_says_which`, `test_the_daemons_child_refused_for_changed_code_waits_too`, `test_a_resume_refused_is_not_kept`, `test_nothing_of_the_workflow_is_evaluated`.

## Done when

With a trust hook, refusing a run twice keeps it once and says the approved lines; without one, stderr and the state directory are exactly as before; `rake test` passes.

## Decisions (made while building)

- **A request is per state root, project name and digest.** With `WF_STATE_DIR` set by hand, two projects can share a state root, and one's request would have shown under the other's name. The 10 are counted per state root.
- **The 7 days are kept here.** Every change first expires an open request a week after it was sent (or opened, if it never was), and drops one that ended, or has no run waiting, a week on. Otherwise runs of a hook that never sent anything would hold a project's ten places for good. A request with a run `starting` is left alone.
- **A run joins only an open request that has a run waiting or starting**; otherwise it opens another.
- **The no-daemon line** follows only the three lines that say the run starts by itself.
- **The 20,000 characters** count the workflow's name as typed too. An asker's role or run over 200 characters is left out.
- **The daemon's child:** `Children#refusal` gave only the last line of what the child said, which is now the new line, so it gives the refusal and what follows it.
- **Text is kept as UTF-8**, whatever the locale; a run whose words aren't UTF-8 isn't kept.
- **`Bundle` refuses a lone file that starts with `# wf bundle 1`.** Its bytes could be another workflow's bundle, so one digest could stand for two programs, one of them shown for approval and the other run. `wf trust` had that too.
- `Git.branch` and the children's fix are outside the slice's files; nobody else owns them.
- The config can't be unreadable at the refusal: `wf run` has read it by then, or has already failed on it.

## Deployment

Not applicable: inert without `sends = [..., "trust"]`.

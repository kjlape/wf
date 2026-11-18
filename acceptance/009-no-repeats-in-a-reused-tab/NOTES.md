# AT-9: a reused session is not sent repeats

Breadcrumb for cycle prompt-shaping 01. dev and the reviewer each keep one
tab for the whole run, so a tab already holds every prompt typed into it and
every result its agent wrote. Round 2's prompts list only what was reported
since that tab's last turn, by someone else: dev's second prompt carries the
reviewer's "Name it better." and not its own "First try."; the reviewer's
second prompt carries "Renamed." and not its own "Name it better.". The
section's header says so: `## Earlier steps (new since your last turn)`.

A first turn in a new tab is shown everything, as before (AT-6, AT-7).

`prompt_excludes` is the counterpart of `prompt_includes`: each piece must
not appear in the turn's prompt.

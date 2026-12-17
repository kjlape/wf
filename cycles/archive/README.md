# Shipped cycles

Plans for cycles that are done, kept for their decisions and status lines. `bin/cycle` lists only `cycles/<name>/`, so these are not offered to `bin/cycle use`. `ROADMAP.md`'s Done table says what each delivered.

| Cycle | Roadmap | Status |
|---|---|---|
| [tui-mvp](tui-mvp/00-overview.md) | TUI MVP | complete (08, r-3439) |
| [run-limits](run-limits/00-overview.md) | 1 | complete (r-84fa, r-30e9, r-4b41) |
| [run-lifecycle](run-lifecycle/00-overview.md) | 2 | done (01 r-aee7; 02, 03, 05 r-d3a9; 04 r-11f7) |
| [parallel-runs](parallel-runs/00-overview.md) | 3 | done (03 r-2455, merged by hand; 04 r-5308, r-2130) |
| [ask-the-owner](ask-the-owner/00-overview.md) | 4 | done (03 r-57ce) |
| [tui-v2](tui-v2/00-overview.md) | 5 | done (01–06 r-2d68; 07 r-ed28) |
| [prompt-shaping](prompt-shaping/00-overview.md) | 8 | done (01–03 r-1866; 04 r-cc68) |
| [resume](resume/00-overview.md) | 7 | done (01–04; 05 in part, r-c4ba) |
| [decoupling-core](decoupling-core/00-overview.md) | 2, part 1 | done (01–09 on branch `decoupling-core`; the installed wf ran this repository's cycle mvp-closeout: r-6a60) |
| [decoupling-onboard](decoupling-onboard/00-overview.md) | 2, part 2 | done (a small Qt app, the client Rails app, a third project, and this repository, each from the installed wf) |
| [mvp-closeout](mvp-closeout/00-overview.md) | 1 and 2 (close-out) | done (01–03 in one `wf run cycle` from the installed wf, r-6a60) |
| [daemon](daemon/00-overview.md) | 1 (after the MVP) | done (01–15 on branch `daemon`; a real machine survived a hard reset, r-ebb8, a planned reboot and a clean reboot, 2026-12-05; `rake e2e:reboot`) |
| [structured-questions](structured-questions/00-overview.md) | none (`pitches/structured-questions.md`) | done (01–04 on branch `structured-questions`; 05, the owner's real run with a real agent, skipped at close-out 2026-12-10, approved by the owner 2026-12-17 from days of real use) |
| [multiplexers](multiplexers/00-overview.md) | none (`pitches/multiplexers.md`) | done (01–10 on branch `multiplexers`; 06's live tmux check ran with the owner's approval; shipped in 0.6.0; closed out 2026-12-17) |
| [inbox-hooks](inbox-hooks/00-overview.md) | none (`pitches/inbox-hooks.md`) | done (01–13 on branch `inbox-hooks`; 13, real questions through GitHub and Fizzy, passed 2026-12-11: r-0217, r-ea8a, r-6b8b, r-c228, r-76ab, r-4143; shipped in 0.7.0) |
| [detach](detach/00-overview.md) | none (`pitches/detach.md`) | done (01–10 on branch `detach`; the ship checkpoints, the owner's real runs, not reported at release, approved by the owner 2026-12-17 from days of real use) |
| [trust-and-step-hooks](trust-and-step-hooks/00-overview.md) | none (`pitches/trust-and-step-hooks.md`) | done (01–19 on branches `remote-owner` (steps) and `remote-owner-trust`; 07, real steps answered on GitHub and Fizzy, passed 2026-12-11: r-7cd5, r-c244, r-e0e4; 18, the security review, its findings fixed; 19, real trust requests on GitHub and Fizzy, passed 2026-12-11: r-2de9, r-0071, r-eef8, r-2bc6, r-64c4, r-8464; shipped: steps in 0.9.0, trust requests in 0.10.0) |

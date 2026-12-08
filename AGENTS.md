In agent-first worktrees:
- Practice TDD with red, green, refactor discipline
- Commit after every meaningful unit of change
- Commit before handing off to anyone else

This repository is public open source. In anything checked in (docs, pitches, cycles, DECISIONS, SPIKES, skills, tests, scripts, commit messages):
- Anonymize clients and other projects: no client names, client repositories, people, infrastructure or file paths; use placeholders such as `acme/storefront`, `example/app` or "a client Rails app"
- Name no machines, hostnames, home directories, private git hosts or personal directory layouts; write "a real machine reachable over SSH", `~/src/app`
- Leave out the owner's family and personal life

Releases (see "Releasing" in README.md):
- Every release bumps `VERSION` in `lib/wf.rb`, in its own commit, before the `v<version>` tag; never tag or re-release an unchanged version
- Add `skill/wf-migrate/<version>.md` when the release changes what workflows say or do
- Offer the owner a release when one seems due: a pitch or cycle closes, a user-visible feature or fix lands on master, or the unreleased changes have piled up. Ask, naming the proposed version and what it would ship; do not tag or push a release without the owner's go-ahead

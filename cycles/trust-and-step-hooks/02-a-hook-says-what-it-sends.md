# 02: a hook says what it sends, and protocol version 2 is written down

Status: done.

- **Depends on:** none. **Parallel with:** 01, 03 (wave 0). **Lane:** B (protocol).
- **Size:** M, est ~140 LOC (bottom-up ~93 × 1.5: config ~15, call ~5, helper ~55, fake ~18). **Axis:** entry method.
- **Files:** `lib/wf/config.rb`, `lib/wf/hooks.rb` (`Hook#sends`), `lib/wf/hooks/call.rb`, `adapters/PROTOCOL.md`, `adapters/lib/wf_hook.rb`, `test/fixtures/wf-hook-fake`, README (the config example under `## Inbox hooks`). Tests: `test/config_test.rb`, `test/hooks_call_test.rb`, `test/wf_hook_helper_test.rb`, new `test/fixtures/wf-hook-fake-v1`.

**Job:** When the owner writes `sends` in a hook's table, wf reads it or says what's wrong with it; and when someone writes an adapter, `adapters/PROTOCOL.md` tells them what version 2 asks, observed via `wf hooks` and the fake adapter answering a version 2 request.

## Behavior

**Config.** `sends` is wf's own key, not passed to the adapter; a list of words from a whitelist. Left out: `["questions"]` (pitch decision 5). It stays optional, so it isn't one of the required `WF_HOOK_KEYS` (`config.rb:34`, `:165`). This slice knows `questions` and `steps`; **08 adds `trust`**, so a release of steps alone refuses the word rather than ignore it. An empty list, a word twice or an unknown word is refused naming its line: `wf: <path>:<n>: sends: unknown "stpes" (known: questions, steps)`.

**Call.** `Call.call(..., protocol: 1)`.

**Helper.** `WfHook.run(handlers, protocols: [1])`: an adapter opts into 2 by saying `protocols: [1, 2]`; without it, as every adapter today, 2 is refused with today's words (`unknown protocol 2 (this adapter speaks 1)`). A third party that loads wf's helper stays safe that way. `VERBS` gains `add`, at protocol 2 only. New, shared by both adapters so their wording is the same:
- `WfHook.posts(body, chars:, bytes:, max: 10) { |block| rendered }`: the item's text as a first post and follow-ups, splitting a literal between lines (within a line only when one line is too long by itself), with the approved `Continues in the next 2 comments.` (`next comment` for one) and `Part 2 of 3`; nil when it takes more than `max`.
- `WfHook.fingerprint(text)`: a sha256 of the text with line ends and outer blanks normalized.

### Protocol version 2 (goes in PROTOCOL.md as written here)

Version 2 is used for steps and trust requests. Questions stay at version 1, unchanged. **An adapter that speaks 1 refuses 2, so it can never post half of one.** wf asks for `poll` at version 2 when any open item is of a version 2 kind; its result covers the questions as in version 1.

`forward`:

```json
{"protocol": 2, "verb": "forward", "hook": {},
 "item": {
   "kind": "trust", "key": "trust-9c1e@acme/storefront", "project": "acme/storefront",
   "title": "Trust and run fix? (acme/storefront)",
   "body": [{"text": "Trust this workflow and start a run?"}, {"literal": "--- workflow.rb\n+++ workflow.rb"}],
   "choices": [],
   "react": "React here\n\n👍 trust this workflow and start every run waiting on it\n👎 decline"
 }}
```

- wf writes every word. The adapter posts them **whole or not at all**: what doesn't fit one post goes on in follow-up comments, marked `wf:part N`, and what would take more than 10 posts is answered `{"too_long": true}`, nothing posted. `…` is never allowed. Titles alone may be cut.
- `text` is a paragraph; `literal` is shown exactly, as code: no markup, mention, link or hidden character in it may act or disappear. (wf has already made invisible characters visible.)
- `choices` is a list of `{"label"}`, each a comment `N. label` marked `wf:option N`, as a question's options. `react`, when there, is the last comment, marked `wf:react`. The order is: item, parts, choices, react. A `forward` for a key that has an item completes it, as in version 1, and never posts `react` while a part is missing.
- Result: `{"ref", "url"}`, plus `"posts"` (below) for an item with `react`.

`add` adds a comment to an open item: `{"item": {"key", "ref"}, "add": {"id": "w-2", "body": [...]}}`, marked `wf:added <id>`, in parts if need be. One already there is not posted again. Result: `{"posts": {...}}`, `{"gone": true}`, or `{"error"}`.

`poll`: each of `items` also has `"kind"`, and `"react": true` for an item that has that comment. For those, beside version 1's signals:
- the `wf:react` comment is reported as a `comment` with `"react": true`;
- `thumbs_down`, shaped as `thumbs_up`, for every 👎 on it;
- `"posts": {"<key>": {"item": "<fingerprint>", "part 2": "...", "react": "...", "added w-2": "..."}}`: what each of wf's own posts on that item says **now**. A post that was deleted is left out. Where the service records when a post was last edited, that time is part of the fingerprint, so an edit put back still shows. An adapter that can't read them puts the item in `errors`.

wf's own comments that are parts or added runs are never reported as comments. `close` is as in version 1.

**The fake adapter** speaks both, logs `add`, and answers it `{"posts": {}}` by default. `wf-hook-fake-v1` speaks 1 only.

## Tests first

- `test/config_test.rb`: `test_a_hook_sends_questions_unless_it_says`, `test_sends_names_what_a_hook_sends_and_is_not_passed_to_the_adapter`, `test_sends_with_an_unknown_word_a_repeat_or_nothing_is_refused_naming_the_line`.
- `test/hooks_call_test.rb`: `test_a_call_at_protocol_2_says_so`, `test_an_adapter_of_version_1_refuses_a_call_at_2`.
- `test/wf_hook_helper_test.rb`: `test_an_adapter_speaks_version_1_unless_it_says_so`, `test_add_is_a_verb_only_at_version_2`, `test_a_short_body_is_one_post`, `test_a_long_body_splits_between_lines_and_every_line_is_there_once`, `test_the_parts_say_how_many`, `test_a_body_of_more_than_ten_posts_is_nil`, `test_one_overlong_line_is_split_not_cut`, `test_a_fingerprint_changes_with_the_text_and_not_with_line_ends`.

## Done when

A config with `sends = ["questions", "steps"]` loads and a misspelt one is refused naming its line; the fake answers a version 2 `forward` and `wf-hook-fake-v1` refuses it; PROTOCOL.md has the section above; `rake test` passes.

## Decisions (made while building)

- `WfHook.run` takes its handlers with braces or without: adapters pass them without, and a method with keywords reads string keys as keywords, so every existing adapter would have broken.
- `WfHook.posts` also takes `join:` (what goes between two rendered blocks, a blank line unless given), as Fizzy's HTML has none. The lines that say it continues are given to the block too, as `text`.
- A `text` that doesn't fit what's left of a post starts the next one, and is split between lines only when it's too long for a whole post. A literal fills what's left.
- An unknown verb's error names only the verbs of the request's version.

## Deployment

Not applicable. An upgrade changes nothing: without `sends` a hook sends only questions.

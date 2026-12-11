# The wf hook protocol, versions 1 and 2

An inbox hook sends an agent's open question to a service the owner already uses, such as GitHub Issues or Fizzy, and brings the owner's answer back. wf does the bookkeeping, the whitelist and the answer rules. An **adapter** does the talking to one service. This file is the whole contract between them: an adapter that follows it works with wf, in any language.

Everything here is version 1, the one questions use, except [Version 2](#version-2), which an adapter may speak too.

## The adapter

- An adapter is an executable file. The owner names it in `config.toml`:

  ```toml
  [hooks.github]
  adapter = "wf-hook-github"
  whitelist = ["octocat"]

  [hooks.github.repos]
  "acme/storefront" = "example/inbox"
  ```

  wf finds `adapter` as an absolute path when it is one, else as the first executable of that name on `PATH`, else in wf's own `adapters/*/<adapter>`. The owner's copy on `PATH` wins over the bundled one. `wf hooks` shows where each hook's adapter was found.
- **One process per call.** For each call wf runs the adapter with no arguments, writes one JSON object (the request) to its stdin and closes it, and reads one JSON object (the result) from its stdout. The adapter exits 0. It keeps no connection open, and wf runs it again for the next call.
- The adapter runs with wf's own environment, unchanged, so a CLI it wraps (`gh`, `fizzy`) finds its own login. Do not rely on the working directory.
- stderr is for people. wf shows its last non-empty line when the call fails (below).
- The adapter keeps no state of its own. Everything it needs is in the request or on the service.

## Every request

```json
{"protocol": 1, "verb": "forward", "hook": {"name": "github", "settings": {...}}, ...}
```

- `protocol`: the integer `1`, or `2` in the requests of [Version 2](#version-2). An adapter refuses a value it does not speak with `{"error": "unknown protocol 2 (this adapter speaks 1)"}` and does nothing else.
- `verb`: `forward`, `poll` or `close`, and at version 2 `add`. An adapter refuses any other verb with `{"error": "unknown verb ..."}` and does nothing else.
- `hook.name`: the hook's name, the `<name>` in `[hooks.<name>]`.
- `hook.settings`: every key of the hook's table except `adapter`, `whitelist` and `sends`, as the owner wrote them: strings, lists of strings, and each sub-table as an object of strings. The adapter defines and checks its own settings; wf passes them untouched. Above, `settings` is `{"repos": {"acme/storefront": "example/inbox"}}`.
- Requests may gain fields in later versions of wf without a new `protocol`. An adapter ignores fields it does not know.

## Keys

A question's **key** is `<run>:<seq>@<project>`, for example `r-3f2a:9@acme/storefront`: the run, the sequence number of its `question.asked` event, and the project's name. It is unique on the owner's machine. To an adapter it is an opaque string.

- `forward` must **embed the key in the remote item** it creates, as the text `wf:key <key>`, hidden from people where the service allows (on GitHub, an HTML comment `<!-- wf:key <key> -->` in the issue body), on the item's last line (see [Markers](#markers)).
- Given a `forward` whose key already has an item (found by that marker, in an item the adapter's own account posted), the adapter **returns that item** and creates nothing. wf can lose its state file; the remote item must never be duplicated.

## Markers

Every comment the adapter posts for wf carries a marker, hidden where the service allows:

- `wf:option N` on the comment for the question's option N (counting from 1);
- `wf:closed` on the comment that says how the question ended (`close`).

Anyone who can write on the service can write a marker, so the adapter trusts one only when **both** hold:

- it is in something posted by **the account the adapter runs as**, and
- it is that text's **last non-blank line**, with nothing else on it.

The same goes for `wf:key` in an item. An item or comment that fails either test is not wf's: the item is never adopted, and the comment is an ordinary one, reported with `option: null`. So when the text above a marker has to be cut to fit the service, keep the marker.

The account alone proves nothing. The adapter's login may be the owner's: an owner answering from the same account the adapter uses is still the owner, and their comments have no marker.

## The verbs

### `forward`: put a question on the service

Request:

```json
{
  "protocol": 1,
  "verb": "forward",
  "hook": {"name": "github", "settings": {"repos": {"acme/storefront": "example/inbox"}}},
  "question": {
    "key": "r-3f2a:9@acme/storefront",
    "project": "acme/storefront",
    "run": "r-3f2a",
    "seq": 9,
    "workflow": "fix",
    "step": "build",
    "role": "dev",
    "text": "Tabs or spaces for the config file?",
    "options": [
      {"label": "Spaces", "description": "matches the rest of the repo"},
      {"label": "Tabs", "description": null}
    ],
    "asked_at": "2026-12-10T10:41:07Z"
  }
}
```

- `question.text` is the question in full and may span lines. `options` is `[]` for a question without options; with options there are 2 to 4, and each `description` is a string or `null`. `seq` is an integer. `asked_at` is ISO 8601 in UTC.
- The adapter creates one item (an issue, a card) showing the question, the run, project, step and role, how to answer (below), and the key's marker. Then, for a question with options, it posts **one comment per option**, in order, each with its `wf:option N` marker.
- How to answer, for the item's text: with options, *👍 the option you pick. To add a note, comment first, then 👍 the option. To answer in your own words, comment and 👍 your own comment.* Without options, *comment to answer.* Each adapter words this for its service.
- If an item with the key's marker exists already (a trusted one: Markers, above), it returns that item and creates no other. It completes an item that a failed `forward` left partly made: for each option whose `wf:option N` comment is missing, it posts that comment, and it never posts a second copy of one that is there.

Result:

```json
{"ref": "example/inbox#12", "url": "https://github.com/example/inbox/issues/12"}
```

- `ref`: a string, the adapter's own handle for the item. wf stores it and gives it back, untouched, in `poll` and `close`. Make it enough to find the item with no other state.
- `url`: a string, the item's web address, for people. wf records it with an answer that came through it.
- `{"error": "..."}` when this question cannot be forwarded (for example `no repo for acme/storefront` when the settings map no repository to its project). wf shows the error on the hook, goes on with its other questions, and offers this one again on a later pass.
- A `forward` that fails after it made the item may say which, with the error, in either form it can take (below): `{"error": "HTTP 502", "ref": "example/inbox#12", "url": "https://github.com/example/inbox/issues/12"}`. wf then closes that item if the question ends before a later `forward` completes it, and takes no answers from it until one does. Without `ref` such an item is left open.

### `poll`: report what people said

Request:

```json
{
  "protocol": 1,
  "verb": "poll",
  "hook": {"name": "github", "settings": {"repos": {"acme/storefront": "example/inbox"}}},
  "items": [
    {"key": "r-3f2a:9@acme/storefront", "ref": "example/inbox#12"},
    {"key": "r-77c0:4@example/app", "ref": "example/inbox#13"}
  ]
}
```

- `items` is every open item of this hook at this version, in one call, so a poll costs one process and as few service calls as the adapter can manage. It can be empty; then the result is `{"signals": []}`.

Result:

```json
{
  "signals": [
    {"key": "r-3f2a:9@acme/storefront", "kind": "comment", "id": "2001", "author": "octocat",
     "text": "1. Spaces — matches the rest of the repo", "at": "2026-12-10T10:41:09Z",
     "url": "https://github.com/example/inbox/issues/12#issuecomment-2001", "option": 1},
    {"key": "r-3f2a:9@acme/storefront", "kind": "comment", "id": "2003", "author": "octocat",
     "text": "and fix .editorconfig while you are there", "at": "2026-12-10T11:02:30Z",
     "url": "https://github.com/example/inbox/issues/12#issuecomment-2003", "option": null},
    {"key": "r-3f2a:9@acme/storefront", "kind": "thumbs_up", "comment_id": "2001", "by": "octocat",
     "at": "2026-12-10T11:03:12Z"}
  ]
}
```

Two kinds of signal, for all the items together, in any order:

- `comment`: one for **every comment** on the item, except wf's own comments that are not options (those marked `wf:closed`). The item's own body is not a comment.
  - `key`: the item's key, from the request.
  - `id`: a string, the comment's id on the service, unique within the item.
  - `author`: a string, the commenter's identity on the service, in the form the owner writes in `whitelist` (a GitHub login, a Fizzy user's email); `null` for an account without one (deleted, or the service's own), whose comments and 👍s wf leaves out.
  - `text`: a string, the comment as written.
  - `at`: a string, when the comment was made, ISO 8601 with a zone, from the service.
  - `url`: a string, the comment's web address, or the item's when the service has none for a comment.
  - `option`: the integer N when the comment carries a trusted `wf:option N` (Markers, above), else `null`.
- `thumbs_up`: one for **every 👍** (GitHub's `+1`) on any of those comments, wf's option comments included. A 👍 on the item itself is not reported.
  - `key`: the item's key.
  - `comment_id`: the `id` of the comment it is on.
  - `by`: a string, who gave it, in the same form as `author`.
  - `at`: a string, when it was given, ISO 8601 with a zone, from the service. wf orders comments and 👍s by `at`, so it is required. For a service that does not say, the adapter reports the time of the poll, with `at_is_poll_time`, and documents that.
  - `at_is_poll_time`: optional, `true` when `at` is the time of this poll because the service does not say when the 👍 was given. wf then orders the 👍 by the first `at` it saw for that `comment_id` and `by`, however often it is reported again. Leave it out when `at` is the service's own.

The adapter **reports everything and decides nothing**:

- It reports every comment and every 👍, by anyone. It never filters by the whitelist (wf applies it, and notes whom it ignored), and never works out which answer a person meant.
- It reports each item's signals as they are now, on every poll, not only the new ones. wf works out what is new and what is already answered. A deleted comment or a removed 👍 simply stops being reported.

A 👍 no longer reported is a 👍 taken back, so an item the adapter could not read must be named in `errors`, below, never left with fewer signals than it has.

- `errors`: optional, the items the adapter **could not read** this time, each key with a one-line message, as in `{"signals": [...], "errors": {"r-77c0:4@example/app": "example/inbox#13: HTTP 502"}}`. wf uses the other items' signals, leaves these items as they were, and takes the hook as failing with the first message, so it polls again on a later pass. An item in `errors` needs no signals; wf uses none it has.

So the shape of `signals` does not depend on polling: a relay told of each comment and 👍 as it happens can hand wf the same objects.

- `gone`: optional, the keys of the items that were **deleted** on the service, as in `{"signals": [...], "gone": ["r-77c0:4@example/app"]}`. wf stops tracking each one, polling and closing it no more, and notes it once; its question stays open in wf and is not forwarded again. Name an item only when the adapter can tell a deletion from lost access. Some services say so outright. Where "not found" may mean either, it counts only with a check that the login still has access: the Fizzy adapter takes a card that answers 404 for deleted while its configured board still reads. An adapter that cannot tell names the item in `errors` instead.

`{"error": "..."}` when none of the items can be read (no login, a service that refuses): wf counts the call as failed, uses no signals, and polls again on a later pass. When only some can't be read (one that may be deleted or out of reach), name them in `errors` instead.

### `close`: say how the question ended and close the item

Request:

```json
{
  "protocol": 1,
  "verb": "close",
  "hook": {"name": "github", "settings": {"repos": {"acme/storefront": "example/inbox"}}},
  "item": {"key": "r-3f2a:9@acme/storefront", "ref": "example/inbox#12"},
  "outcome": {"kind": "answered_remote", "text": "Answered via github (octocat): picked Spaces."}
}
```

- wf sends `close` once the question has ended: answered through this hook, answered in wf (`wf reply` or the TUI), or closed unanswered because its step or its run ended.
- `outcome.text` is what to say, written by wf. `outcome.kind` says which way it ended, today `answered_remote`, `answered_local`, `step_ended` or `run_ended`; an adapter posts `text` and does not depend on the set of kinds.
- The adapter posts one comment with `outcome.text` and the `wf:closed` marker, then closes the item. An item already closed is not an error. If a comment marked `wf:closed` is already there (a retried `close`), the adapter may skip posting another.
- wf does not poll an item again once it is closed; later replies there are ignored.

Result: `{}`; `{"gone": true}` when the item was deleted on the service, told as for `poll`'s `gone` and treated the same; or `{"error": "..."}` when the item could not be closed; wf tries again on a later pass.

## Version 2

Version 2 is used for steps and trust requests. Questions stay at version 1, unchanged. **An adapter that speaks 1 refuses 2, so it can never post half of one.** wf polls the open items of each version in a call of their own, questions at 1 and the rest at 2, so an adapter that goes back to speaking 1 keeps its questions.

### `forward` at version 2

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
- `choices` is a list of `{"label"}`, each a comment `N. label` marked `wf:option N`, as a question's options. `react`, when there, is the last comment, marked `wf:react`. The order is: item, parts, choices, react. A `forward` for a key that has an item completes it, as in version 1, and never posts `react` while a part is missing. It completes only one whose posts so far say what it would post: the item there may be the short form wf sends for one that was `too_long`, and choices under it would be answered unseen. If they don't, it posts nothing and answers `{"error", "ref", "url"}` (the item's).
- Result: `{"ref", "url"}`, plus `"posts"` (below) and `"parts"` for an item with `choices` or `react`. `parts` is how many posts its body took, the item itself among them; `posts` names each of those (`item`, `part 2` up to `part <parts>`), each of its `choices` and its `react`. Read them back from the service, and answer `{"error", "ref", "url"}` unless each post is there once and reads as it was sent: wf compares every later reading with this one. wf never takes an answer on a trust request whose result doesn't name them all; it takes no 👍 on a step whose `forward` didn't report its item and choices, and sends it again on each pass.

### `add` at version 2

`add` adds a comment to an open item: `{"item": {"key", "ref"}, "add": {"id": "w-2", "body": [...]}}`, marked `wf:added <id>`, in parts if need be. One already there is not posted again. Result: `{"posts": {...}, "parts": N}`, where `parts` is how many posts the run took and `posts` names each (`added w-2`, `added w-2 part 2` up to `part N`); `{"gone": true}`; or `{"error"}`.

### `poll` at version 2

Each of `items` also has `"kind"`, `"react": true` for an item that has that comment, and `"posts": true` for one with choices. Beside version 1's signals:
- with `react`, the `wf:react` comment is reported as a `comment` with `"react": true`, and `thumbs_down`, shaped as `thumbs_up`, for every 👎 on it;
- with `react` or `posts`, `"posts": {"<key>": {"item": "<fingerprint>", "part 2": "...", "option 1": "...", "react": "...", "added w-2": "..."}}`: what each of wf's own posts on that item says **now**, read after its 👍s. A 👍 counts only if every post still says what `forward` (or `add`) said it did; if one doesn't, wf closes the item and sends a new one, under another key. A post that was deleted is left out, and so is one the service hides. Where the service records when a post was last edited, that time is part of the fingerprint, so an edit put back still shows. An adapter that can't read them puts the item in `errors`.
- with `react`, `"closed": ["<key>"]`: the ones that are closed on the service, or that have wf's closing comment (a trusted `wf:closed`), whatever has happened to them since. wf takes no answer from them: it may have closed one and forgotten that, its state having been restored from a backup. Left out when there are none.

In `posts`, the further parts of an added run are `added w-2 part 2`, and on.

wf's own comments that are parts or added runs are never reported as comments. `close` is as in version 1.

## Results and failures

- **A result** is one JSON object on stdout, on one line, with exit status 0. Results may gain fields; wf ignores those it does not know.
- **`{"error": "<one line>"}`, exit 0**: the adapter ran but could not do this call. The text is shown to the owner as is, so make it say what is wrong (`no repo for acme/storefront`, `fizzy: not authenticated`). For `forward` it is about that one question; for `poll` and `close`, about the call.
- **Anything else is the hook failing**: a non-zero exit, stdout that is not one JSON object, or no result within **60 seconds** (wf kills the adapter's process group). The 60 seconds cover the whole call: reading the request, exiting, and closing stdout and stderr, so an adapter must not leave a child running that holds them open. The error wf shows is stderr's last non-empty line. One failed call does not stop wf's pass: it goes on to its other questions, the poll and the other items' closes (after a timeout, to no more calls of that verb), and the hook is failing with the first failure. A failing hook is retried on later passes, backing off up to five minutes.
- A failed `forward` may say with its `error`, on stdout, what item it left (`ref`, `url`: see [`forward`](#forward-put-a-question-on-the-service)), whether it exits 0 or not.
- An adapter that hits an unexpected error says so on stderr and exits non-zero, rather than guess. The shared helper does this for any exception: `{"error": "<message>"}` on stdout, the message on stderr, exit 1.

## The helper for Ruby adapters

`adapters/lib/wf_hook.rb` is the helper wf's own adapters use. It needs only Ruby's standard library and does not load wf.

```ruby
#!/usr/bin/env ruby
require_relative "../lib/wf_hook"

WfHook.run(
  "forward" => ->(req) { { "ref" => "...", "url" => "..." } },
  "poll" => ->(req) { { "signals" => [] } },
  "close" => ->(req) { {} }
)
```

- `WfHook.run(handlers)` reads the request, refuses a `protocol` other than 1 (or those it is given: `protocols: [1, 2]`, after the handlers, for an adapter that speaks version 2 too) and a verb without a handler with `{error}` (exit 0), calls the verb's handler with the request (a Hash with string keys) and writes its Hash result as one JSON line (exit 0). An exception in a handler becomes `{"error": "<its message's first line>"}`, also written to stderr, with exit 1. A `WfHook::Error` whose `item` is set (`{"ref" => ..., "url" => ...}`) gives those with it.
- `WfHook.sh(*argv, input: nil)` runs a command without a shell, with `input` on its stdin, and returns its stdout. When the command fails it raises `WfHook::Error` with `<command>: exit <n>: <stderr's last line>` (`<command>: not found` when there is no such command), so a failed `gh` or `fizzy` becomes an `{error}` that says what the CLI said.
- `WfHook.posts(body, chars:, bytes:, max: 10, join: "\n\n") { |block| rendered }` is a version 2 item's `body` as the text of each post it takes, the item itself first, or nil when it takes more than `max`. The block renders one `{"text"}` or `{"literal"}` block for the service; `join` goes between two. `chars` and `bytes` are what one post may hold, less the marker the adapter adds. A long literal is split between its lines, and the posts say `Continues in the next 2 comments.` and `Part 2 of 3`.
- `WfHook.parts(names)` is a version 2 result's `parts`, of the names in its `posts`.
- `WfHook.fingerprint(text)` is what a post says, for `posts` in a version 2 result: a sha256 that line ends, and blanks around the whole, don't change.

`test/fixtures/wf-hook-fake`, the adapter wf's own tests script, is a short example of the whole shape.

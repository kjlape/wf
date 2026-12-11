# 01: a question is one kind of item

Status: not started.

- **Depends on:** none. **Parallel with:** 02, 03 (wave 0). **Lane:** A (core).
- **Size:** M, est ~130 LOC (bottom-up ~85 × 1.5; mostly moved code). **Axis:** rule (kind separated from pass). A preparatory slice for a developer.
- **Files:** new `lib/wf/hooks/kinds.rb`, new `lib/wf/hooks/kinds/question.rb`, `lib/wf/hooks/{pass,poll,close,state}.rb`, `lib/wf/hooks.rb` (requires). Tests: new `test/hooks_kinds_test.rb`. Not `call.rb` or `config.rb` (02).

**Job:** When I add a kind of thing hooks can send, I write one file under `hooks/kinds/` and add it to one list, observed via `test/hooks_kinds_test.rb`, which adds a toy kind and runs it through a whole pass.

## Goal

Everything `pass.rb`, `poll.rb` and `close.rb` know about questions moves behind one interface, so steps (04) and trust (13 to 15) don't edit them. Nothing the owner sees changes.

## Behavior

What is question-only today: candidates (`Pass#open_questions`, `pass.rb:142`; `follow_roots`, `:86`), `forwarded?` by `<run>:<seq>` (`:132`), the request field `question`, the poll's `with_question` / `record` (`poll.rb:166`, `:196`), and `Close#outcome` (`close.rb:49`).

A **kind** is an object built per pass with the hook, env, clock, owner key and state, that answers:

| Call | Returns |
|---|---|
| `name`, `sends`, `protocol` | `"question"`, `"questions"`, `1`. `name` goes in the state item's `kind`; `sends` is the config word that turns it on |
| `outgoing` | every item that should be out now: `Outgoing(root:, key:, body:)`, `body` the request's fields besides `protocol`, `verb` and `hook`. What can't be read goes to `refuse.(key, why)` |
| `sent?(outgoing, items)` | whether it is out already (a question: by key, or root and `<run>:<seq>`) |
| `follow(items)` | repairs items whose project moved (a question: `follow_roots`) |
| `open(key, item)` | what its signals are for: `Target(open:, options:)`, or nil when that can't be told now (the item is left alone) |
| `decide(signals, target, held:)` | `Answers.decide`'s shape |
| `record(key, item, said, reading)` | `:recorded`, `:hold`, or the refusal to note. `reading` is everything the poll said about this item |
| `late(key, target, answer)` | the note for an answer that came too late, or nil |
| `ended(key, item)` | an `Outcome::Ended`, or nil while it is open |
| `update(key, item)` | further calls for an open item as `[[verb, body, ->(result) { }]]`; `[]` for a question |

- `Kinds::ALL = [Kinds::Question]`; a state item with no `kind` is a question, so old state files read as they are.
- A pass: for each kind `follow`, then `outgoing` and forward; `update` for the open items; one `poll` for all of them; then `close`. A pass polls and closes items of every kind in `ALL`, whether or not the hook still sends it.
- `Pass`'s `@call` takes `protocol:` and passes it to the call only when it isn't 1, so this slice doesn't need 02. The poll is at the highest protocol among its items; a close at its item's.
- A timeout still stops its verb for the pass, whatever the kind; one kind that raises an unforeseen error fails the hook but leaves the other kinds their turn.

## Tests first

`test/hooks_kinds_test.rb`, with a toy kind (key `toy-1@alpha`, no run behind it):
- `test_a_kind_added_to_the_list_is_forwarded_polled_recorded_and_closed`
- `test_an_item_without_a_kind_is_a_question`
- `test_an_item_of_a_kind_not_in_the_list_is_left_alone` (an older wf reading a newer state file)
- `test_one_kinds_failure_leaves_the_others_their_turn`
- `test_held_when_record_says_hold_and_recorded_on_a_later_pass`

Every existing `test/hooks_*_test.rb` passes **unedited**: that is the proof nothing changed.

## Done when

The toy kind goes through a pass with no edit to `pass.rb`, `poll.rb` or `close.rb`; no `question` is named in those three files; the existing hook tests pass unedited; `rake test` passes.

## Decisions (made while building)

None yet.

## Deployment

Not applicable: a local change.

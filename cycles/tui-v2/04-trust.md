# 04: trust

Status: not started.

## Goal

After a `workflow.rb` change merges, the TUI says the workflow is not trusted, shows what changed, and trusts it on a key. Today the owner finds out when the next `wf run` is refused, and trusts it in a shell.

## Behavior

- **What is checked.** Each poll reads `workflow.rb` in the TUI's working directory (where `wf run` would read it), computes its digest with `Wf::Trust.digest`, and asks the trust store whether it is trusted. There is no check without a `workflow.rb`. `App::Poll` carries `untrusted: <digest>` or nil.
- **What the owner sees.** While untrusted, the top line says `workflow.rb not trusted; t reviews`, after the out-of-date message when both apply.
- **`t`** on the inbox, while untrusted: the pager opens, titled `workflow.rb  <first 12 of the digest>`, with the digest in full, then `git log -p -1 -- workflow.rb` (the commit that last changed it, with its diff; decision C). In that pager, `t` trusts it through the same code as `wf trust <digest>`, with the commit's short sha as the record's note, and the bottom line says `trusted workflow.rb (<first 12>)`. Esc closes it without trusting. On the inbox while trusted, `t` does nothing.
  - If `workflow.rb` changed between opening the pager and pressing `t`, the trust is refused (`workflow.rb changed while you read it; t again`) and the pager reopens on the new version.
- **`wf trust`** and the TUI share one function for "trust this digest, with this note" (`Wf::Trust`'s, if it already has one), so the two cannot drift.
- **README**: the top line's message and `t`.

## Tests

- App: `t` while untrusted opens the trust pager, and `t` in it asks for a trust of that digest. Esc does not trust. `t` while trusted does nothing.
- The loop, with a temp trust store and repo: an untrusted `workflow.rb` sets `untrusted`; `t`, `t` writes the trust record with the commit's sha as its note, and the next poll clears `untrusted`; a `workflow.rb` changed after the pager opened is refused and reread.
- Frame: the top line while untrusted, alone and together with the out-of-date message.
- AT-1 to AT-8 pass unchanged.

## Done when

The owner sees an untrusted workflow in the TUI, reads its last change, trusts it there, and the next `wf run` starts, and `rake test` passes.

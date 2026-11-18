# 02: whole results

Status: proposed.

## Goal

No earlier result is cut where the agent cannot tell. Today a result over 2000 characters is cut in the prompt and ends with the blob's path (r-2d68's `review_5`, 2,148 characters, lost its last lines). After this iteration, a long result is shown as an opening and a path to read (decision B1), and the prompt says plainly that there is more.

## Behavior

- **`Render.earlier_section`**, for a result over `EARLIER_TEXT_LIMIT` (2000 characters, unchanged): it shows the first `EARLIER_HEAD_LINES` (20) lines, cut further to `EARLIER_HEAD_CHARS` (1,000) characters if they are longer, then one line: `[wf: <n> characters in all; read the whole result: <path>]`. The header gains the size: `### review_5 (approve, 2148 characters; read the file)`.
- A result at or under the limit is shown whole, as now.
- The path is the blob's absolute path (`Store#blob_path`), which the agent can read from its worktree. The prompt names the path, not `$WF_STATE_DIR/...`, so the agent does not have to expand it.
- **DECISIONS** replaces the line "A prompt shows at most 2000 characters of each result" with the new rule. LEAKS §13 gets an addendum.

## Tests

- `Render.turn` with a 2,148-character, 40-line result: the first 20 lines, the `[wf: 2148 characters in all; read the whole result: <path>]` line, the header with its size; none of lines 21 to 40.
- A long result on one line (no newlines): its first 1,000 characters, then the line.
- A result of exactly 2000 characters: whole, no line.
- AT-1 to AT-8 pass unchanged (their results are short).

## Done when

A long result is never cut without the agent being told to read the file, the docs say so, and `rake test` passes.

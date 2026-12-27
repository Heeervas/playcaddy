# Simple Game Import

Adds games from a CSV, text or JSON list, replacing Playnite's SimpleGameImporter. It
only proposes games to Core: it never runs, downloads or deletes anything, and has no
network access.

## Starting an import

Pass a file from the import folder (the host maps `fs.read:simple-import` to it), or up to
8 KiB of pasted text as `content` with a `format`:

```json
{"action":"simple-import.import","path":"games.csv","request_id":"click-81"}
```

`request_id` must be unique per click and reused on retries. `format` is `csv`, `lines` or
`json`, and is taken from the extension (`.csv`, `.tsv`, `.txt`, `.ndjson`, `.jsonl`, `.json`)
when omitted.

- **csv**: a header row, then RFC 4180 records separated by commas, semicolons or tabs
- **lines**: one title, or one JSON object, per line
- **json**: an array of objects

| Column | Notes |
|---|---|
| `title` (or `name`) | required |
| `platform`, `source` | optional text |
| `install_dir` | absolute Windows path; marks the game as installed |
| `executable` | `.exe`, absolute or relative to `install_dir` |
| `play_uri` | launcher link; becomes the first play action |
| `tags` | separated by `;`, `,` or `\|`, or a JSON array |
| `playtime_minutes` | whole minutes, sent as a baseline that never replaces sessions |

**Limits:** 24 KiB and 500 rows per file, set by the host's per-call step budget. Split
larger lists: importing them separately does not duplicate games.

## Safety

Rows are rejected, not repaired. Executables cannot be shells, script hosts or
interpreters, network or device paths, contain `..`, streams, arguments or shell
characters. Links must use a launcher scheme Core allows (`steam`, `uplay`,
`com.epicgames.launcher` and so on). `playcaddy:` links are refused too, so a list cannot
trigger PlayCaddy's own commands. Core checks everything again at launch.

## Duplicates and results

Title, platform and source identify a game, ignoring case, spacing, ™ and ®. Punctuation
counts, so "C" and "C++" stay separate. The first row wins within a list. That identity is
the `store_game_id`, so importing an edited list updates the same games.

Jobs handle 10 rows each and queue the next one. The final result and the settings
page give the proposed, duplicate, rejected and failed counts. The result also names the
row and reason of the first 10 rejections. If Core refuses a whole batch, the job fails without
moving on, so a retry repeats it with the same keys. A malformed file stops there and keeps
the rows already accepted.

## Tests

From this directory:

```sh
cat src/main.lua tests/test_simple_import.lua | lua5.1 -
```

In the sandbox, load both files as one chunk and call `run_test(1)`, `run_test(2)`
and so on, so each test gets its own step budget. MIT; see [LICENSE](LICENSE).

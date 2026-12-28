# Simple Game Import

Adds games from a CSV, text or JSON list, replacing Playnite's SimpleGameImporter. It
only proposes games to Core: it never runs, downloads or deletes anything, and has no
network access.

## Starting an import

Put the lists in the plugin's own folder, which opens from its card ("Abrir su carpeta"), and press "Importar las listas de
su carpeta". Every list there is imported, up to 10, and the card says how each one went. The lists stay where they are;
importing them again updates the same games.

The kind of list comes from the extension: `.csv` and `.tsv`; `.txt`, `.ndjson` and `.jsonl`; `.json`. Other files are left alone.

A request may also name one list of that folder in `path`, or bring up to 8 KiB of text as `content` with a `format`
(`csv`, `lines` or `json`). `request_id` is unique per press and the same on a retry.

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

**Limits:** 64 KiB and 1,000 rows per file, verified end-to-end inside one persistent
10-million-step and 16 MiB Lua sandbox VM. Split larger lists: importing them separately does
not duplicate games.

## Safety

Both `action.invoke` and `job.run` run the same strict validator before reading anything.
Rows are rejected, not repaired. Paths and executables cannot be reserved Windows device
names (`CON`, `PRN`, `AUX`, `NUL`, `COM1`-`COM9`, `LPT1`-`LPT9`, `CONIN$`, `CONOUT$`),
shells, script hosts or interpreters, network or device paths, contain `..`, streams,
arguments, control characters or shell characters. Links must use a launcher scheme Core
allows (`steam`, `uplay`, `com.epicgames.launcher` and so on). `playcaddy:` links are
refused too, so a list cannot trigger PlayCaddy's own commands. Core checks everything
again at launch.

## Duplicates and results

Title, platform and source identify a game, ignoring case, spacing, ™ and ®. Punctuation
counts, so "C" and "C++" stay separate. The first row wins within a list. That identity
hashes to a compact deterministic `store_game_id`, so importing an edited list updates the
same games.

Jobs handle up to 25 rows (or 200 scanned records) each, persist a coherent resumable
checkpoint (`offset`, counters, and compact `seen` digest set) in plugin KV before
queueing the next page, and bind continuations to a byte-order-sensitive 64-bit content
digest (`digest16`) of the source file. If a continuation enqueue fails, retrying the job
resumes from the persisted checkpoint without double-counting already-committed rows, and
the checkpoint is cleared only after the final summary is saved. Every failure has a plain sentence in `error`. The final result and the settings page give the proposed, duplicate, rejected and failed counts. The result also
names the row and reason of the first 10 rejections. If Core refuses a whole batch, the job fails without
moving on, so a retry repeats it with the same idempotency keys. A malformed file
stops there and keeps the rows already accepted.

## Tests

From the root of the repository: `scripts/test.sh --plugins`. MIT; see [LICENSE](LICENSE).

# Extra Metadata

Finds logos, trailers, microtrailers and soundtracks already on disk, records them per
game and imports them through Core. It takes over the data side of Playnite's
ExtraMetadataLoader; playback and layout stay in Core. No network access.

## Files

The host maps the `fs.read:extra-metadata` scope to the configured folder. The plugin
only lists directories and never reads media bytes. Names ignore case.

| Path under `games/<game GUID>/` | Role |
|---|---|
| `Logo.png` | `logo` |
| `VideoTrailer.mp4` | `trailer` |
| `VideoMicrotrailer.mp4` | `microtrailer` |
| `soundtrack`, `music` or `theme` + `.mp3`, `.ogg`, `.flac`, `.wav`, `.m4a` | `soundtrack` |
| Any of those audio types in `Music Files/` | `soundtrack` (25 per game) |

Reparse/symlink files and `Music Files` directories, non-directory `Music Files`,
empty or oversized files, `..`, control characters, shell metacharacters, and reserved
Windows device names (`CON`, `PRN`, `AUX`, `NUL`, `COM1`-`COM9`, `LPT1`-`LPT9`, `CONIN$`,
`CONOUT$`) are rejected and never imported. Core must still check the real path and file
contents: this plugin only sees names and sizes.

## Scans

- **Scan Extra Metadata** (`extra-metadata.scan`) imports every file of one game again.
- `game.imported` and `metadata.resolve` import only new or changed files of one game.
- `library.sync` and `extra-metadata.scan_library` queue a chain of background jobs, up
  to 5 games each, ordered by ID. Games without a Playnite GUID are counted as `skipped`;
  unreadable directories are counted as `failed`. If queueing or scanning fails, the
  settings summary records a terminal failed state instead of staying on `Running`.

`fs.read` is called with `{scope, op: "list_dir", path}` and must return `entries` (names,
or objects with `name`, `size`, `modified`, `is_dir`, `is_reparse`, `is_symlink`). Send
`size` and `modified`: without both, files cannot be recognised as unchanged and are
imported on every scan. A missing folder is `{"exists":false}`. An error or a truncated
listing leaves the index untouched.

`media.import` receives `{game_id, role, scope, path, mime, size_bytes}` with
`replace_policy: "atomic_new_file"`, so Core writes a new file and never changes one
that may be hard-linked to Playnite. Positive confirmation is required (`ok: true` or 2xx
`status_code`; `null`, non-2xx, or error replies are refused, reported, and retried by the
next scan).

**Integration limit:** `core/media` currently has no destination for soundtracks under
`extra/games/`. They are indexed and get a badge either way, but Core must add that
role before their import can succeed.

`game.badges` shows Logo, Trailer, Microtrailer and Soundtrack from the last scan. It
reads only the plugin's own index.

## Tests

From this directory:

```sh
cat src/main.lua tests/test_extra_metadata.lua | lua5.1 -
```

In the sandbox, load both files as one chunk and call `run_test(1)`, `run_test(2)`
and so on, so each test gets its own step budget. MIT; see [LICENSE](LICENSE).

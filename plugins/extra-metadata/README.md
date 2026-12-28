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

- The button on a game (`extra-metadata.scan`) imports every file of that game again. It is only offered
  to games that came from Playnite, because their folder is named after its GUID.
- `metadata.resolve` imports only new or changed files of one game.
- `library.sync` and `extra-metadata.scan_library` first list the `games` folder, once. If it cannot be read
  the scan ends there and says so. Then a chain of jobs goes over the library, 1,000 games each, and opens
  only the folders that exist; a job ends early after 600 files or 150 folders. When not one file could be
  added the chain stops, because the rest would fail too.
- The settings page shows when the last scan was, and how many games and files or why it stopped.

`fs.read` is called with `{scope, op: "list_dir", path}` and must return `entries` (names,
or objects with `name`, `size`, `modified`, `is_dir`, `is_reparse`, `is_symlink`). Send
`size` and `modified`: without both, files cannot be recognised as unchanged and are
imported on every scan. A missing folder is `{"exists":false}`. An error or a truncated
listing leaves the index untouched.

`media.import` receives `{game_id, role, scope, path, mime, size_bytes}` with
`replace_policy: "atomic_new_file"`, so Core writes a new file and never changes one that may be
hard-linked to Playnite. A refused file is tried again by the next scan.

Music is only listed: the app has no place for it yet, so no import is asked for.

`game.badges` shows Logotipo, Tráiler, Microtráiler and Música from the last scan. It
reads only the plugin's own index.

## Tests

From this directory:

```sh
cat src/main.lua tests/test_extra_metadata.lua | lua5.1 -
```

In the sandbox, load both files as one chunk and call `run_test(1)`, `run_test(2)`
and so on, so each test gets its own step budget. MIT; see [LICENSE](LICENSE).

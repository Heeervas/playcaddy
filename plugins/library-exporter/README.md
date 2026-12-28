# Library Exporter

Writes the whole library to a file, hidden games and copies included. Offline.

| Action | File |
|---|---|
| `library-exporter.export` | `library.csv` |
| `library-exporter.markdown` | `library.md` |
| `library-exporter.json` | `library.json` |

The menu of a game offers only the first, **Exportar toda la biblioteca a CSV**. Each game has its id, name, store,
whether it is installed and the seconds played; no paths and no notes. CSV uses CRLF records and quoted text, and an
apostrophe before anything a spreadsheet would run as a formula. Markdown escapes delimiters and markup.

Each job writes 700 games and queues the next. `settings.library-exporter` shows the last export.

## What it needs from the app

The app does not run `fs.write` yet, so today the button answers that the file could not be written. The contract has
no way yet to write a file in several parts. This plugin proposes: `scope:"exports"`, one of the three paths,
`content`, `atomic:true`, `row_offset`, `final`, and the `handle` the app gave with the part before. The app keeps the
unfinished file and puts it in its place only with `final:true`.

## Tests

Evaluate `src/main.lua` and `tests/test_library_exporter.lua` as one Lua 5.1 chunk:

```sh
cat src/main.lua tests/test_library_exporter.lua | lua5.1 -
```

MIT; see [LICENSE](LICENSE).

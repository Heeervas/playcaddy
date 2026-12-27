# Library Exporter

Offline Protocol v1 Lua package. **Export library** invokes
`library-exporter.export`. Example `action.invoke` parameters:

```json
{"action":"library-exporter.export","game_ids":[3,7],"format":"csv","request_id":"export-42"}
```

Omit the selection for the full library, including hidden and secondary games.
A context `game_id` selects one game unless `full:true`. A selection must contain
1–128 distinct positive IDs. Alternatively pass a complete `games` array of at
most 12 rows. Supply a distinct request ID for each export; reuse it for retries.

The settings slot lists `csv` (default), `markdown` / `md`, and `json`. The
catalog contains only ID, name, source, installed flag and effective seconds,
not paths or notes. Name plus source is limited to 256 UTF-8 bytes per row.
CSV uses CRLF records, doubled quotes and quoted text; an apostrophe guards
formula prefixes `=`, `+`, `-`, `@` and carriage returns even after leading
whitespace. Leading UTF-8 BOMs are removed. Markdown replaces control bytes
with spaces and escapes delimiters and markup. JSON is one array, including `[]`
when empty.

Omit `path` and `filename` or set each to the exact fixed filename for the
format: `library.csv`, `library.md` or `library.json`. Other values return
`invalid_path` before the plugin queries games or writes anything.

## Broker expectations

1. `games.query` returns `{games,has_more}` or `{games,total}` in stable order.
   Pages use limit 12 and a row offset. Selected pages requery only remaining
   `game_ids` from offset zero. A supplied `revision` must remain stable.
2. `fs.write` receives `scope:"exports"`, fixed `library.csv`, `library.md` or
   `library.json` path, `content`, `atomic:true`, `row_offset`, and `final`.
   The parent must stage non-final chunks privately, return `{ok:true,handle}`,
   validate the handle and offset on continuation, deduplicate retries, expire
   abandoned staging, and atomically replace the destination **only on final**.
   The plugin has no direct filesystem access.
3. `jobs.enqueue` sends its `payload` to `job.run` for the next chunk; `pending:true`
   is not a completed export. Writes require `{ok:true}`. After final acknowledgment
   `kv.set` saves `last_export` (path, format, count). `cached:false` means the file
   succeeded but saving this summary failed.

## Tests

Run `tests/test_library_exporter.lua` and `tests/test_export_boundaries.lua`
separately. Prepend `src/main.lua` to each fixture and evaluate it as one Blood
`pkg/lua` chunk (500,000 steps, 16 MiB). Each fixture returns the passed case
count and checks broker requests, not a physical filesystem implementation.

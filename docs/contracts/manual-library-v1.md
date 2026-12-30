# Manual library v1

These are Core APIs for the library worker, not new plugin permissions or UI commands. Use the `playcaddy.app` runtime methods below. Both write operations refuse `app.read_only` with `AppError.InvalidAction`. They close the database before reloading the library and updating the Flow projection. They neither start a game nor open a dialog.

## Add one game

`app.create_manual_game(input)?` returns the new `i64` ID. For example:

```blood
let id = app.create_manual_game(ManualGameInput {
    name: "Orbit", platforms: ["Console"], emulator_path: r"C:\Emulators\Player.exe",
    emulator_args_template: "-f -g {ImagePath}", rom_path: r"D:\Games\Orbit II.iso",
})?
```

- `name` is required (1–256 Unicode characters after trimming). A blank `source` becomes `Manual`. `platforms`, `genres` and `tags` default to empty lists; terms are trimmed and deduplicated. `favorite` and `installed` default to false. An install directory, program or ROM implies installed.
- A name alone creates no action. For PC games, supply `executable_path` and optional `arguments`. For emulation, supply both `emulator_path` and `rom_path` instead. Use exactly one standalone `*` or `{ImagePath}` in the template; enclosing that marker in double quotes is also accepted. An empty template means `*`. The generated `File` action passes the quoted path as one argument. The same ROM is stored as a `Name`/`Path` entry in `roms_json` for the editor.
- Use absolute drive paths and `.exe` programs. `working_dir` defaults to `install_directory`, then the program's parent. Core rejects control characters, quotes in paths, UNC/device paths, traversal, reserved components, brace placeholders (`{`/`}`), shell syntax on program/working-directory paths, and known interpreter names; ROM filenames may contain characters such as `&` because they are passed as a single quoted argument without a shell. It validates the result with the normal launch planner. This is input validation, not a check of the binary's identity or existence: choose trusted programs only.
- The insert uses schema v1, the existing ID allocator, FTS, editor term/action writers and manual field ownership. The media owner is `manual-` plus the first 32 hex characters of SHA-256 over `id:name`, so intentional copies never share an owner. The source is an editor `source` term, **not** a fabricated store product ID. A label alone does not grant store-specific actions.

## Paste, preview, import

`app.preview_simple_list(raw)` uses the current game summaries without I/O. Inside the package, `parse_simple_list(raw)` and `preview_simple_import(existing, entries)` are the pure steps. The worker preview also checks persisted identities, hidden games and secondary copies. Input is at most 1,000 data rows and 65,536 UTF-8 bytes, with optional UTF-8 BOM. An oversized paste gives an empty preview and fails import as a whole. Blank lines and lines beginning with `#` or `//` are ignored. Examples:

```text
1. Hades II
2) Orbit | PC | Manual | Favorites, Co-op
• C++
```

The same drawer accepts CSV/TSV (comma, semicolon or tab; double embedded quotes), JSON arrays of objects, or one JSON object per line. Use `title` or `name`, optionally `platform`, `source`, `install_dir`/`install_directory`, `executable`/`exe`, `play_uri`/`uri`, `tags`, `playtime_minutes`/`playtime`. A relative executable requires an absolute install directory. Only approved launcher URIs are accepted. Minutes initialize the imported baseline; existing sessions are never changed.

`app.import_folder_lists()` processes up to ten regular TXT, CSV, TSV, JSON, JSONL or NDJSON files by name under `plugin-files/simple-game-import/`. Each file is a separate transaction with its own result. Re-imports use `game_sources` with provider `simple-game-import` and the original `sgi:` identity over title, platform and source, not a binding to the store named in `source`. A known identity is always skipped, even after a rename.

For plain pastes the `- ` and `* ` bullets also work. There is no pipe quoting. Missing platform, source and tags use `SimpleImportOptions.default_platform`, `default_source` and `default_tags` respectively. A nonempty tag column replaces the default list.

The first occurrence in the paste wins. Matching lowercases Unicode, collapses whitespace and removes `™` and `®`, but keeps punctuation. An exact match wins over any suggestion. Similarity uses substring length ratio ≥80% or bounded Damerau–Levenshtein distance ≤2 for titles of at least six characters. The highest percentage wins; ties keep the first candidate. A similar title is a warning, **not** permission to overwrite or merge games.

`app.import_simple_list(raw, options)?` rechecks SQLite titles, including hidden and suppressed copies, in the same transaction that inserts all accepted games. Thus a preview can differ from the final report. `skip_duplicates` defaults to true; false permits exact copies of existing games but never repeats a line from the same paste. `SimpleImportReport` contains `created_ids` in input order, `skipped_duplicates` (batch and library), `similar_matches`, one-based `invalid_lines` and `enrichment`. Malformed rows are skipped; a database failure rolls back the batch.

### Refresh after commit

`auto_enrich` defaults to true. It **returns a plan**, not a claim that a download started. With no new games or when disabled, the plan is empty. The worker can submit each request using `RefreshCommand.Start` or call the runtime directly with `PluginKeys` available:

```blood
let report = app.import_simple_list(raw)?
for request in report.enrichment {
    let handle = app.enqueue_refresh_batch(request)?
    // Keep handle.batch_id for status/cancellation and show handle.skipped.
}
```

`build_enrichment_plan` produces one `Metadata` request scoped to `Games(created_ids)`, `MissingOnly`, empty `fields` and `providers`. Empty lists request all supported facts and art (cover, background, icon, logo, trailer and microtrailer) from eligible providers. Providers may need keys or a real store ID. An empty batch ID means no work. Queue failure does not undo the import; retry the request, not the paste.

`core/app/refresh.blood` filters both providers and allowed writes. Metadata batches do **not** authorize `hltb.upsert` or `achievements.upsert`. Neither current plugin subscribes to import or metadata-change events:

- `hltb` displays durations already in the library. Its refresh action reports that live lookup is unavailable.
- `success-story.refresh` is a separate user action for a linked Steam game, with the plugin enabled and Steam credentials configured. A pasted name does not provide that link.

## Direct export

`app.export_library(format, scope, options)?` returns UTF-8 text. `app.export_library_to_file(dest, format, scope, options)?` publishes it directly through Core, without plugin `fs.write`. Both use a read-only database connection, including in read-only sessions. File export is an explicit user-directed file write.

`ExportScope.All` is the default. `Ids(ids)` selects the supplied set, not the order; an empty set exports zero rows. Both scopes omit hidden games unless `ExportOptions.include_hidden` is true. Rows are ordered by game ID; terms follow their stored ordinals. The `playcaddy.db.ExportRow` allowlist is:

```text
id, name, source, platforms, installed, favorite, hidden, playtime_s, last_activity,
critic_score, community_score, user_score, hltb_main_s, hltb_extra_s, hltb_complete_s,
achievements_unlocked, achievements_total, completion_status, genres, tags,
developers, publishers, release_date
```

Source falls back to the primary store if no source term exists. Playtime uses the same baseline, native sessions and adjustments as the library table. Achievement counts are aggregated separately. No settings, keys, notes, raw actions, ROMs, media paths or arguments are selected. `include_paths` defaults to false and only opts into `install_directory`; unsafe and home-directory paths are left out. Game `name` is exported verbatim so real titles (for example `.hack//G.U. Last Recode` or `The Bearer & The Last Flame`) are never corrupted; other free-text metadata fields redact recognizable drive/root/UNC/URI paths and `authorization:` / credential key-value markers. Treat user-entered names and tags as publishable data only after reviewing them.

The package's `render_library_export` emits `Csv` (no BOM, CRLF, doubled quotes, apostrophe before formula-like text, numeric cells unquoted), `Json` (typed array with list fields and nullable numbers) or `Markdown` (summary and escaped table). Tabular formats join lists with comma-space and leave missing numbers blank.

Choose a trusted, existing directory and a `.csv`, `.json` or `.md` leaf matching the format. No traversal, device names, network paths, alternate streams, symlink parents or `flow.json`. Core uses `std.sys.Fs.write_atomic` for exclusive temporary sibling creation and rename, never truncating the old destination or trusting a pre-existing `.tmp`. Invalid destinations fail with `InvalidAction`; publication errors return `Projection`.

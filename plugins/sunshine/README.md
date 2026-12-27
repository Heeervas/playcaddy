# Sunshine exporter

**Full access / trusted, not sandboxed.** Approve the worker and the local
Sunshine configuration before use. Launch with hidden console pipes in the
parent Job Object; the host owns hard cancellation and idle exit. No dialogs,
service restart, network, shell execution or access to PlayCaddy's database.

## Build and test

Python 3.11+ standard library. From this package, with PyInstaller available
in the Windows build environment, produce the manifest entry (not committed):

```powershell
py -m PyInstaller --clean --onefile --console --name sunshine-worker src/main.py
```

Run from source via `python3 -B src/main.py`. On Linux run
`python3 -B -m unittest discover -s tests -v` for live NDJSON, disposable
configurations, link checks and injected final-rename failure.

## Protocol v1

Send one UTF-8 JSON-RPC 2.0 object per line (1 MiB maximum); wait for the
correlated response. Only `initialize` selects the path. For example:

```json
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocol":1,"settings":{"apps_path":"C:\\Sunshine\\config\\apps.json"}}}
{"jsonrpc":"2.0","id":2,"method":"action.invoke","params":{"action":"sunshine.export","game":{"id":7,"name":"Arcade"}}}
{"jsonrpc":"2.0","id":3,"method":"action.invoke","params":{"action":"sunshine.remove","game_id":7}}
```

- `library.sync`, `job.run` or the `sunshine.sync` action accepts `{"complete":true,"games":[{"id":7,"name":"Arcade"}]}`. Send the **entire desired export set**, not a page. An empty complete snapshot removes all managed entries. Duplicate/invalid IDs abort the batch. No snapshot means no library/job work.
- `ui.resolve` reports `settings.sunshine`, `game.badges` and the current `game.context_actions` toggle. `metadata.resolve` returns null; `shutdown` exits. `deadline_ms` is absolute Unix time in milliseconds.
- Only entries with a valid `playcaddy-game-id` string are managed. Keep that field intact. A matching title or URI does **not** imply ownership. IDs are positive integers or opaque ASCII deep-link identifiers. Sunshine's [detached command](https://github.com/LizardByte/Sunshine/blob/master/src/process.cpp) uses Windows Explorer to open `playcaddy://launch/<id>` through the registered handler. Display names never enter the command; dollar signs are escaped for Sunshine's environment expansion.

## Storage and recovery

Use an existing, absolute, local `apps.json` (UTF-8, up to 8 MiB) with an
`apps` array. UNC, traversal, links, reparse points and multiply linked files
are refused. Use a trusted directory and serialize edits with Sunshine: the
worker rechecks the input before replacement, but this is not a lock against
concurrent writers or malicious directory swaps. Other apps and top-level
fields are preserved as JSON values, not whitespace. Changed exports replace
`apps.json.bak` with the exact previous bytes before replacing `apps.json`;
both use flushed sibling temp files and atomic rename. Repeating an unchanged
export leaves the backup intact. To roll back, stop editing, verify and restore
the `.bak` copy, then reload Sunshine. Reload after exporting if required.

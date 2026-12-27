# Ludusavi save backups

**Full access / trusted, not sandboxed.** Approve both the worker and the local
Ludusavi CLI. Launch the worker headlessly in PlayCaddy's Job Object. The host
owns in-flight cancellation, idle exit and hard wall deadlines for the tree.
The worker creates no UI. Its child receives an argv array, closed stdin and
no console on Windows. The CLI must support `--no-interactive`, `--api`,
`--no-manifest-update` and `--no-cloud-sync`. Install/update its manifest
separately. No command, executable or CLI flags are accepted from a game.
Use an absolute local path to `ludusavi.exe` in a trusted directory. The worker
checks the path at initialization and again before each launch, rejecting links,
reparse points and DOS device names. This does not lock the file against swaps.

## Build and test

Python 3.11+ standard library. From this package, with PyInstaller available
in the Windows build environment, produce the manifest entry (not committed):

```powershell
py -m PyInstaller --clean --onefile --console --name ludusavi-worker src/main.py
```

Keep console **pipes** for RPC; the parent must suppress window creation.
Run from source with `python3 -B src/main.py`. On Linux run
`python3 -B -m unittest discover -s tests -v` for live bidirectional NDJSON
with a temporary executable standing in for Ludusavi. No real saves needed.

## Protocol v1

One UTF-8 JSON-RPC 2.0 object per line (1 MiB maximum); one outstanding call
per direction. Respond to `plugin:N` requests before awaiting the worker's
result. Example initialization (replace the path with an approved local binary):

```json
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocol":1,"settings":{"cli_path":"C:\\Tools\\ludusavi.exe","auto_backup":true}}}
```

- `library.sync` or `job.run` with `{"event":"game.session_ended","game_id":7,"session_id":42,"title":"Arcade"}` schedules a passive backup via `jobs.enqueue` (grant `jobs.schedule`). Supply a stable `session_id`, `idempotency_key` or `ended_at` for deduplication. `auto_backup:false` disables automatic work. An absent title triggers `games.query` by ID.
- Return the enqueued `{kind,payload}` plus `job_id` to `job.run`. Jobs can only back up. `jobs.progress` is best effort. CLI output is bounded at 4 MiB and execution at 120 seconds or the earlier `deadline_ms` (Unix milliseconds).
- `action.invoke` accepts `{"action":"ludusavi.preview","game":{"id":7,"name":"Arcade"}}`. Preview lists up to 64 paths (512 characters each); `ludusavi.backup` writes saves. `ludusavi.restore` overwrites live saves and **requires `confirmed:true`** from an explicit user action. No automatic restore or modal prompt. Supply the exact Ludusavi title, not a fuzzy match. Do not retry destructive operations automatically after a timeout or transport failure; check local saves first.
- Only a successful single-game backup caches `{bytes,count}` for non-ignored files under `backup:<game_id>` via `kv.set`. `cached:false` distinguishes a cache failure from a CLI failure. `ui.resolve` returns the last successful summary via `kv.get` for `game.badges`, plus `game.context_actions` and `settings.ludusavi`. `metadata.resolve` is inert; `shutdown` exits.

CLI reference: [commands](https://github.com/mtkennerly/ludusavi/blob/master/docs/cli.md) and [JSON schema](https://github.com/mtkennerly/ludusavi/blob/master/docs/schema/general-output.yaml).

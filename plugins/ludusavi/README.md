# Ludusavi

`ludusavi` backs up game saves automatically after a session ends (`game.session_ended`, deduplicated in KV before invoking the CLI) or on demand (`ludusavi.backup`), and supports preview-bound safe restore (`ludusavi.restore.preview` -> `ludusavi.restore.confirm`). Destructive restore confirmation is accepted **only** via canonical `action.invoke` `"ludusavi.restore.confirm"` (never `job.run` or undeclared aliases).

The plugin first asks Ludusavi which of its games this is, by its number in Steam or GOG or else by its title, and goes on only when there is one answer. A copy counts only when Ludusavi says that every file went well. It uses his own Ludusavi settings for where copies go and how many stay, never touches the cloud and never updates Ludusavi's list of games.

## Safe Restore Contract
- Never auto-restores.
- `ludusavi.restore.preview` queries Ludusavi's `backups --api` schema to resolve a concrete backup ID and metadata digest (never leaving `"latest"` unresolved), inspects the target snapshot (`restore --preview --api --backup <id>`), lists affected files and whether newer local saves would be overwritten, and issues a single-use, time-bounded stale-preview token bound to a SHA-256 content fingerprint of the current local save files (and registry changes).
- `ludusavi.restore.confirm` requires canonical `action.invoke`, an explicit host-verified `game_running: false` assertion, matching `game_id`, concrete resolved `snapshot_id`, fresh token, matching backup metadata digest, and unchanged live local save contents; it consumes and verifies deletion of the single-use preview token in KV **before** invoking `restore --api --force --backup <id>` and aborts fail-closed on any drift or KV failure.

## Full access
It is a program of its own, not Lua in the sandbox, because it has to start another one. It opens no window, runs only the file he chose, without a shell, and passes the game's name after `--`. The app asks him before it runs it the first time.

## Tests
`python3 -B -m unittest discover -s plugins/ludusavi/tests` runs the worker as a real subprocess with a fake Ludusavi CLI.

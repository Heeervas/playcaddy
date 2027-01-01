# Ludusavi

`ludusavi` backs up game saves automatically after a session ends (`game.session_ended`, deduplicated in KV before invoking the CLI) or on demand (`ludusavi.backup`), and supports preview-bound safe restore (`ludusavi.restore.preview` -> `ludusavi.restore.confirm`). Destructive restore confirmation is accepted **only** via canonical `action.invoke` `"ludusavi.restore.confirm"` (never `job.run` or undeclared aliases).

The plugin first asks Ludusavi which of its games this is, by its number in Steam or GOG or else by its title, and goes on only when there is one answer. A copy counts only when Ludusavi says that every file went well. Unless he says otherwise in the settings below, it uses his own Ludusavi settings for where copies go and how many stay. It never touches the cloud and never updates Ludusavi's list of games.

## Settings
| Key | Meaning | When empty |
|---|---|---|
| `cli_path` | Ludusavi itself | nothing runs |
| `backup_path` | An existing folder on a local disk, passed as `--path` to `find`, `backup`, `backups` and `restore` | Ludusavi's own folder |
| `full_limit`, `diff_limit` | 1 to 100, passed to `backup` as `--full-limit` and `--differential-limit` | Ludusavi's own limits |

A folder that is missing, on the network or behind a link, or a limit that is not a number from 1 to 100, stops the work with a sentence that says so; it never falls back to the default. `backup_path` is `text`, not `folder`, because the app treats every `folder` field as required.

What happens when a game closes is the app's setting `saves.post_session_mode`: `auto` (the default) queues the copy, `ask` shows a passive prompt and `off` does nothing. `saves.skip_games` holds the games that are left out.

## Safe Restore Contract
- Never auto-restores.
- `ludusavi.restore.preview` queries Ludusavi's `backups --api` schema to resolve a concrete backup ID and metadata digest (never leaving `"latest"` unresolved), inspects the target snapshot (`restore --preview --api --backup <id>`), lists affected files and whether newer local saves would be overwritten, and issues a single-use, time-bounded stale-preview token bound to a SHA-256 content fingerprint of the current local save files (and registry changes).
- `ludusavi.restore.confirm` requires canonical `action.invoke`, an explicit host-verified `game_running: false` assertion, matching `game_id`, concrete resolved `snapshot_id`, fresh token, matching backup metadata digest, and the same `backup_path` as in the preview, and unchanged live local save contents; it consumes and verifies deletion of the single-use preview token in KV **before** invoking `restore --api --force --backup <id>` and aborts fail-closed on any drift or KV failure.

## Full access
It is a program of its own, not Lua in the sandbox, because it has to start another one. It opens no window, runs only the file he chose, without a shell, and passes the game's name after `--`. The app asks him before it runs it the first time.

## Tests
`python3 -B -m unittest discover -s plugins/ludusavi/tests` runs the worker as a real subprocess with a fake Ludusavi CLI.

# Ludusavi

`ludusavi` backs up game saves automatically after a session ends (`game.session_ended`, deduplicated per `session_id`) or on demand (`ludusavi.backup`), and supports preview-bound safe restore (`ludusavi.restore.preview` -> `ludusavi.restore.confirm`). Both `action.invoke` and `job.run` are supported.

The plugin first asks Ludusavi which of its games this is, by its number in Steam or GOG or else by its title, and goes on only when there is one answer. A copy counts only when Ludusavi says that every file went well. It uses his own Ludusavi settings for where copies go and how many stay, never touches the cloud and never updates Ludusavi's list of games.

## Safe Restore Contract
- Never auto-restores.
- `ludusavi.restore.preview` inspects the target snapshot (`restore --preview --api`), lists affected files and whether newer local saves would be overwritten, and issues a single-use, time-bounded stale-preview token bound to a SHA-256 fingerprint of the current local save files.
- `ludusavi.restore.confirm` requires matching `game_id`, `snapshot_id`, fresh token, game-not-running guard, and unchanged local save files; it aborts if the game started, the preview expired, or local saves changed since preview.

## Full access
It is a program of its own, not Lua in the sandbox, because it has to start another one. It opens no window, runs only the file he chose, without a shell, and passes the game's name after `--`. The app asks him before it runs it the first time.

## Tests
`python3 -B -m unittest discover -s plugins/ludusavi/tests` runs the worker as a real subprocess with a fake Ludusavi CLI.

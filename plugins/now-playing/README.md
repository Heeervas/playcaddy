# Now Playing

Offline Protocol v1 Lua plugin. No HTTP, raw file access, IPC client or windows.
OBS can read `status.txt`. A separately configured local Discord bridge can
read `status.json`; the plugin itself never sends presence to Discord.

## Host contract

`initialize` accepts `{"settings":{"privacy_mode":true}}` (default on). Route
both activation events through `job.run` or `library.sync`, in order:

```json
{"event":"game.started","session_id":11,"game":{"id":7,"name":"Arcade","is_hidden":false,"is_nsfw":false}}
{"event":"game.session_ended","session_id":11,"game_id":7}
```

- Include the title (`game.name`, `title` or `name`, up to 256 UTF-8 bytes) on public starts. Supply privacy metadata on the game or event: `is_hidden`/`hidden`, `is_nsfw`/`nsfw` or NSFW tags. **Missing flags are not inferred**. Privacy mode projects hidden/NSFW starts as idle, without a title or game ID. Explicitly disabling it allows those titles on the live overlay only, never in the recent feed.
- `fs.write` requests `{scope:"now-playing",path,content,atomic:true,idempotency_key}`. The broker owns the output directory and atomic replacement of **each** file. JSON contains `{"playing":true,"game_id":7,"title":"Arcade"}` or `{"playing":false}`. Text is a single clean title or empty. Titles in both files and the recent feed have tags, stray angle brackets and script URL prefixes removed. No two-file transaction: on `projection_failed`, retry the event to repair a possible partial update.
- Plugin-owned `kv.get`/`kv.set` key `recent` stores a revision and up to eight most recently started public games (newest first). A live title also stores a game ID digest and optional session digest for matching end events. Only public games store the raw active ID. These digests are for matching, not anonymization. Matching ends clear the projection; stale ends for another active game or distinct session are ignored. Supply session IDs on both events to distinguish re-launches. A failed cache commit reports `cache_failed`; retry before sending later events. Shutdown is not a session end, since workers may be evicted while a game runs.
- `ui.resolve` exposes `settings.now-playing`; metadata and unrelated events are inert, and there are no actions. Keep inputs compact: the local decoder caps JSON at 64 KiB and 16 levels; the sandbox independently limits each invocation to 500,000 steps.

## Offline tests

From this directory, concatenate the entry and test chunk (no module loader):

```sh
(cat src/main.lua tests/test_now_playing.lua; echo 'run_tests()') | lua -
```

For Blood `pkg/lua`, evaluate the concatenated source once, then call each
`test_*` global independently with the host's limits (500,000 steps per call,
16 MiB, depth 64). The test chunk supplies a fake broker; never ship it as entry.

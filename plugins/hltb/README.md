# HowLongToBeat

PlayCaddy Protocol v1 Lua pilot. Import, metadata changes and **Refresh
HowLongToBeat** resolve completion times for one game. Only the normalized
title goes to `howlongtobeat.com`; library IDs stay local. The plugin has no
filesystem access, credentials, direct sockets or dialogs.

## Host contract

The host owns JSON-RPC framing and lifecycle. The Lua globals accept and return
JSON strings; `host_call(method, params_json)` returns the result JSON. Example
`metadata.resolve` or `job.run` parameters:

```json
{"game_id":7,"title":"Portal 2: GOTY","job_id":8}
```

`action.invoke` adds `"action":"hltb.refresh"`. A `game` with `id` and `name`
also works. Without a title, `games.query` must return a matching row in `games`.
The title matcher folds ASCII case, punctuation, trademarks and common trailing
editions. It prefers exact normalized titles, tolerates one edit in a long ASCII
word and rejects tied IDs, changed numbers and extra words.

The pilot uses the broker's GET example `/search?q=<percent-encoded title>`.
`http.request` must return `status_code` and `body` (JSON text, byte array or
object) with results like:

```json
{"data":[{"game_name":"Portal 2","game_id":42,"comp_main":3600,"comp_plus":7200,"comp_100":10800}]}
```

**Integration limit:** the broker authorizes this URL; that does not establish
that the live service returns JSON there. Tests use synthetic responses. HTML,
malformed responses, HTTP errors (including `rate_limited` for 429), ambiguous
matches and missing positive durations leave prior data alone. No automatic
retry, redirects, alternate hosts or private API fallback. Provide compact
results: JSON inputs are limited to 64 KiB and 16 levels, and the host also
limits execution steps.

`hltb.upsert` receives the local game ID, decimal-string `hltb_id`, canonical
URL and durations **in seconds**, with missing estimates represented by `null`.
Only after success does `kv.set` cache `{title,summary}` under `hltb:<game_id>`.
Both writes carry content-based idempotency keys. A cache failure returns
`cached:false` without misreporting the upsert. `jobs.progress` is best effort.

`ui.resolve` returns `{slot,component,payload}` or JSON `null`. `details.hltb`
uses the supplied `hltb` summary or `kv.get`'s `value.summary`, never HTTP. The
payload contains `main_story_s`, `main_extra_s`, `completionist_s`, `url`,
`hltb_id` and the renderer’s positive `entries` list. No data means no section.
`game.context_actions` and `settings.hltb` are declarative.

## Offline tests

From this directory, concatenate the entry and test chunk so no loader is needed:

```sh
cat src/main.lua tests/test_hltb.lua | lua5.1 -
```

MIT; see [LICENSE](LICENSE).

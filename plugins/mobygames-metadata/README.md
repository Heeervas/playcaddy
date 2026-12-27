# MobyGames Metadata

PlayCaddy Protocol v1 Lua provider. Use **Refresh MobyGames metadata** or send
`metadata.resolve` / `job.run` a local ID, title and host time in milliseconds:

```json
{"game_id":7,"title":"Example","now_ms":1730000000000}
```

`action.invoke` adds `"action":"mobygames-metadata.refresh"`. A nested `game`
with `id` and `name` also works. A missing title is looked up by local ID.

## Broker and pacing

`auth.request` uses `provider:"mobygames-metadata"` and `interactive:false`.
Prefer `{handle}`: the host must attach `api_key` to authenticated requests
with that `auth_handle`. If the broker supplies `{api_key}` instead, the plugin
percent-encodes it on the fixed API URL only. The broker must redact query
strings. No credentials in settings, KV, progress or result objects.

Run **one serialized worker per API key**. `kv.get` for `next_request_ms` must
return `{value}` (absent/null on first use). Its `now_ms` takes precedence
over host-provided request time. Use a consistent clock across restarts. A
`kv.set` reservation must succeed before each GET. Calls less than 1,000 ms
apart return `rate_limited` and `retry_after_ms` without sending a request.
429 persists a cooldown (broker `retry_after_ms`, clamped to 1 s–1 day;
60 s default). No sleeping or automatic retries. Missing clock, invalid state
and failed reservations fail closed. KV get/set is not a distributed lock;
the host must serialize workers sharing credentials.

The [MobyGames API](https://www.mobygames.com/api/) `GET /v1/games` search
requests up to three normal-format rows. A single exact title match (ASCII
case-insensitive) supplies plain description, Moby score, genres, perspectives,
platforms and earliest release date. Only `https://cdn.mobygames.com/` sample
covers and screenshots are proposed for import.

## Protocol and offline verification

`library.sync` is an explicit skipped success. `ui.resolve` supports only
`game.context_actions` and `settings.mobygames-metadata`. HTTP replies need
`status_code` (or `status`) and `body` (compact JSON text or object or byte vector).
Non-200 responses, including 429 and 5xx, return `ok:false` with the status.
Use small responses: the local JSON reader caps inputs at 64 KiB and depth 16;
the host's 500,000-step / 16 MiB limits can bind earlier, especially for byte
vectors. The host owns transport, deadlines, credentials and redaction.

`games.propose` sends `game_id`, `provider`, `external_id` and nonempty
`fields`; `media.import` sends the same identity plus `kind` and `url` (up to
12 distinct pairs). Writes require `ok:true`. Keys include the operation, canonical
payload length and two 32-bit hashes, not the payload itself. Identical retries
reuse the key; a later failure does not roll back earlier acknowledged proposals.

For each `tests/test_*.lua`, concatenate `src/main.lua` and that file in a
separate Blood `pkg/lua` evaluation (500,000 steps, 16 MiB). The HTTP and
write tests exercise 8 KiB inputs. Tests use synthetic broker replies,
not live provider sessions. Core authorization checks permissions, not the
availability of the host adapters described above. [MIT](LICENSE).

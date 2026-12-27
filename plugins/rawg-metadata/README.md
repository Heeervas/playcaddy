# RAWG Metadata

PlayCaddy Protocol v1 Lua provider. Data supplied by [RAWG](https://rawg.io/).
Use **Refresh RAWG metadata** from a game or send `metadata.resolve` or
`job.run`:

```json
{"game_id":7,"title":"Example"}
```

`action.invoke` adds `"action":"rawg-metadata.refresh"`. A nested `game` with
`id` and `name` works too. An omitted title is queried by local ID.

## Broker and matching

`auth.request` uses `provider:"rawg-metadata"` and `interactive:false`. With a
`{handle}` result the broker must inject `key` on GETs using `auth_handle`.
If it instead supplies `{api_key}`, the plugin percent-encodes it only on the
fixed API origin. Redact query strings in the broker. Never put keys in KV or
plugin settings.

GET `https://api.rawg.io/api/games` with a precise search and up to three
rows. Require a unique exact title (ASCII case-insensitive). When descriptions
are absent, fetch `/api/games/{id}` and check its ID before any proposals.
Prefer `description_raw` to stripped markup. Preserve fractional RAWG scores,
Metacritic, genres, tags, platforms and release date. Only HTTPS background
images and screenshots on `media.rawg.io` are eligible. The background and
synthetic screenshot ID -1 are excluded from the screenshot list.

After acknowledged proposals, `kv.set` saves only `{title,rawg_id}` under
`rawg:<game_id>`. `mapping_failed` means proposals succeeded but the local
mapping was not confirmed. No automatic retries.

## Protocol and offline verification

`library.sync` is an explicit skipped success. `ui.resolve` supports only
`game.context_actions` and `settings.rawg-metadata`. HTTP replies need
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

# ScreenScraper Metadata

PlayCaddy Protocol v1 Lua provider. Use **Refresh ScreenScraper metadata**
with ROM context, or pass this object to `metadata.resolve` / `job.run`:

```json
{"game_id":7,"platform_id":1,"rom":{"crc32":"abcdef12","filename":"Example.zip","size_bytes":1024}}
```

`action.invoke` adds `"action":"screenscraper-metadata.refresh"`. `platform_id`
is the numeric **ScreenScraper system ID**, not a local database ID. Supply at
least one of `crc32` (8 hex digits), `sha1` (40 hex digits) or `filename`
(basename only). ROM fields may also be top-level, or under `game.rom` with
`game.id` and `game.platform_id`. No filesystem access. Only the supplied ROM
identifiers, optional size and system ID are sent, never ROM bytes or paths.

## Broker and mapping

`auth.request` asks for a noninteractive `screenscraper-metadata` handle.
The host must bind `auth_handle` to developer credentials and optionally
account credentials for the [ScreenScraper API](https://www.screenscraper.fr/webapi2.php).
GET `https://api.screenscraper.fr/api2/jeuInfos.php` with `output=json` and
`softname=PlayCaddy`. The `www` documentation origin is not a media source.

Read `response.jeu`; reject an explicit system mismatch. Choose Spanish then
English independently for synopsis and genre names, and extract developer,
publisher, earliest release date and player range. Box2D, Wheel, MixImage,
Fanart and Video map to cover, logo, miximage, background and video. Only
query-free HTTPS links on `neoclone.screenscraper.fr` or `media.screenscraper.fr`
are eligible; credential-bearing API links must not enter import records.
429 returns `rate_limited`; 430/431 return `quota_exceeded`. No retry loop.

## Protocol and offline verification

`library.sync` is an explicit skipped success. `ui.resolve` supports only
`game.context_actions` and `settings.screenscraper-metadata`. HTTP replies need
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

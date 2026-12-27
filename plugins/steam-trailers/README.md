# Steam Trailers

Replacement for Playnite's SteamTrailers. It finds a game's Steam
trailer and microtrailer and hands their URLs to Core's `media.import`. No
filesystem access, credentials or dialogs.

## Focus

A click on **Fetch Steam trailer & microtrailer** (`steam-trailers.fetch`) only
calls `jobs.enqueue` with `priority: "background"`. The queued job does the lookup
and import and reports through `jobs.progress`. The plugin has no `run:*` or
`launch.request` capability, so it cannot start a player or any other process.

`game.imported` and `metadata.resolve` do nothing until `auto_fetch` is on, since a
full trailer can exceed 100 MB. `library.sync` never downloads.

## Provenance & Lookup

1. **Strict Steam provenance:** Requires verified `primary_source` / `source` of
   `steam` or `steam-library` before any network request. Non-Steam games (even with
   a stray `steam_appid`) and conflicting Steam IDs are rejected locally with zero
   HTTP calls. Provenance fields are preserved across queued job payloads.
2. For a verified Steam game, use `steam_appid` / `store_game_id`, or if absent,
   search `storesearch` and accept one exact normalized title (ties fail).
3. Read `appdetails?appids=<id>&filters=movies` on `store.steampowered.com` and take
   the first highlighted movie. A response must have an explicit boolean `success`
   field before `not_found` is cached; malformed shapes like `{"620":{}}` are never
   cached.
4. Offer Core these URLs in order until it returns a positive write confirmation
   (`ok: true` or 2xx `status_code`; `null`, 404, or error replies are rejected):

| Role | Candidates |
|---|---|
| `trailer` | `mp4` URL in the reply, `store_trailers/<movie>/movie480.mp4` or `movie_max.mp4`, then `hls_h264` |
| `microtrailer` | `microtrailer.mp4` beside the HLS manifest, then `store_trailers/<movie>/microtrailer.mp4` |

Checked against Steam on 2026-12-27: `appdetails` lists only DASH and HLS. The plain
MP4 files answered for older movies and returned 404 for the newest ones, which is
why HLS is the last candidate. It is declared as `format: "hls"` with
`application/vnd.apple.mpegurl`, never as MP4. **Core must be able to save an HLS
stream for those trailers.** If it refuses, the job reports `partial` or `import_failed`.

**Host separation:** `store.steampowered.com` is allowed for API `http.request` ONLY.
Every `media.import` URL must be HTTPS on one of the five Steam video CDN hosts
(`video.akamai.steamstatic.com`, `video.fastly.steamstatic.com`,
`cdn.akamai.steamstatic.com`, `shared.akamai.steamstatic.com`,
`shared.fastly.steamstatic.com`), with no credentials, port, fragment, percent escape
or `..`, and end in `.mp4` or `.m3u8`. All write idempotency keys use compact
deterministic 64-bit hex digests (`digest16`).

## Settings

`steam-trailers.configure` accepts `quality` and `auto_fetch`:

- `480p` (default): plain 480p file, or the stream with `max_height: 480`
- `max`: largest file, or the uncapped stream
- `microtrailer-only`: no full trailer

## Failures and backoff

HTTP 429 and 5xx (at either API or download stage) return `rate_limited` or
`server_error` with `retryable: true`, `reason`, and `retry_after_s` (60 s, doubling to
1 hour across consecutive failures, including consecutive download-stage 429s), stop
the remaining requests of that job and are never cached as "no trailer". Partial
results with a download-stage 429/5xx also propagate `retryable: true`, `reason`, and
`retry_after_s`. Backoff clears only when all requested downloads succeed. The sandbox
has no clock: send `now_s` (Unix seconds) on the outer job envelope or payload to have
early jobs refused as `backing_off`.

Only definite results are cached under `game:<id>`. A click always looks again.

## Tests

From this directory:

```sh
cat src/main.lua tests/test_steam_trailers.lua | lua5.1 -
```

In the sandbox, load both files as one chunk and call `run_test(1)`, `run_test(2)`
and so on, so each test gets its own step budget. MIT; see [LICENSE](LICENSE).

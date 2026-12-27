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

## Lookup

1. Use `steam_appid`, or `store_game_id` when the game's source is Steam.
   Otherwise search `storesearch` and accept one exact normalized title. Ties fail.
2. Read `appdetails?appids=<id>&filters=movies` and take the first highlighted movie.
3. Offer Core these URLs in order until it accepts one:

| Role | Candidates |
|---|---|
| `trailer` | `mp4` URL in the reply, `store_trailers/<movie>/movie480.mp4` or `movie_max.mp4`, then `hls_h264` |
| `microtrailer` | `microtrailer.mp4` beside the HLS manifest, then `store_trailers/<movie>/microtrailer.mp4` |

Checked against Steam on 2026-12-27: `appdetails` lists only DASH and HLS. The plain
MP4 files answered for older movies and returned 404 for the newest ones, which is
why HLS is the last candidate. It is declared as `format: "hls"` with
`application/vnd.apple.mpegurl`, never as MP4. **Core must be able to save an HLS
stream for those trailers.** If it refuses, the job reports `partial` or `import_failed`.

Every URL must be HTTPS on one of the six Steam hosts in `plugin.toml`, with no
credentials, port, fragment, percent escape or `..`, and end in `.mp4` or `.m3u8`.
The broker does not check `media.import` URLs today; Core should repeat this check
and not follow redirects to other hosts.

## Settings

`steam-trailers.configure` accepts `quality` and `auto_fetch`:

- `480p` (default): plain 480p file, or the stream with `max_height: 480`
- `max`: largest file, or the uncapped stream
- `microtrailer-only`: no full trailer

## Failures and backoff

HTTP 429 and 5xx return `rate_limited` or `server_error` with `retryable` and
`retry_after_s` (60 s, doubling to 1 hour), stop the remaining requests of that job and
are never cached as "no trailer". The wait is shared by all games. The sandbox has no
clock: send `now_s` (Unix seconds) in job parameters to have early jobs refused as
`backing_off`. Without it, the host must honour `retry_after_s`.

Only definite results are cached under `game:<id>`. A click always looks again.

## Tests

From this directory:

```sh
cat src/main.lua tests/test_steam_trailers.lua | lua5.1 -
```

In the sandbox, load both files as one chunk and call `run_test(1)`, `run_test(2)`
and so on, so each test gets its own step budget. MIT; see [LICENSE](LICENSE).

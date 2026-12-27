# GG.deals

PlayCaddy Protocol v1 Lua price comparison. No checkout, browser launch or direct network access.

## Refresh and display

`metadata.resolve` and `job.run` accept `{"steam_app_id":42,"region":"es"}` or `{"steam_app_ids":[42,77],"region":"eu"}`. `action.invoke` adds `"action":"gg-deals.refresh"`. A single app ID can also come from `game.steam_app_id` or a matching `games.query` row for `game_id`. Local game IDs are never used as Steam IDs. Regions: `es` (default), `eu` and `us`.

One request sends 1–100 distinct positive Steam AppIDs to `https://api.gg.deals/v1/prices/by-steam-app-id/?ids=…&region=…`. It looks up only requested keys in `success:true, data:{"42":…}`. Each record supplies `url` and `prices` (`currentRetail`, `currentKeyshops`, `historicalRetail`, `historicalKeyshops`, optional `currency`). Store integer cents in `price:<region>:<app_id>`. Zero is valid. Missing entries, invalid amounts and currency mismatches do not replace good data. The result reports `cached` and `skipped`; a failed write reports the prior count, not atomic batch success.

`game.badges` prefers the current official price, falling back to keyshops. Low is the lower available historical price across both channels. `details.details` separates channels and shows only `https://gg.deals/` links to `game`, `dlc` or `pack` pages, with an optional two-letter lowercase region and optional trailing slash (e.g. `https://gg.deals/es/game/portal-2/`). Empty results collapse. UI resolution never invokes HTTP or auth. Settings and **Refresh GG.deals price** are declarative.

## Broker requirements

`auth.request` uses provider `gg-deals`, `kind:"api_key"`, `interactive:false`. It must return an opaque `handle`. The parent must redeem `http.request.auth_handle` only for this API host, inject the `key` query parameter and redact it from logs. No raw key in Lua, cache or plugin-generated URLs. The v1 broker checks authorization, not key injection.

Return `status_code` and compact decoded JSON `body` for batch responses. Text and small byte vectors also work. The request asks for 15 s / 48 KiB. JSON inputs are limited to 64 KiB and 16 levels; use smaller batches for verbose payloads within the host's instruction budget. No redirects or automatic retries. HTTP 429 (`rate_limited`) and 5xx (`server_error`) retain the status and leave the cache untouched.

Offline fixtures, not a live API test. Evaluate both files as one chunk (returns the pass count):

```sh
cat src/main.lua tests/test_gg_deals.lua | lua5.1 -
```

MIT; see [LICENSE](LICENSE).

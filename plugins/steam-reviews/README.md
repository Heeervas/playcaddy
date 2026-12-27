# Steam Reviews

Protocol v1 Lua replacement for ReviewViewer and SteamViewer. Import, metadata
changes and `job.run` use the cache. **Refresh Steam reviews** bypasses it.
`library.sync` is inert. No credentials, web view or executable UI.

## Provenance and freshness

```json
{"game_id":7,"steam_appid":"220","now_s":100}
```

`action.invoke` adds `"action":"steam-reviews.refresh"`. Supply a positive
local game ID (or `game.id`) and a positive, canonical unsigned 32-bit Steam
AppID. Accepted claims are `steam_appid` / `steam_app_id`, or a Steam or
`steam-library` source with `store_game_id`, `appid` or `app_id`. A game can
supply `sources` records like `{"plugin_id":"steam","store_game_id":"220"}`.
With only a local ID, `games.query` must return the matching row in `games`.
No title search, local-ID fallback or unqualified app ID. Malformed or
conflicting claims fail closed. The same check gates network access, cache
reads, badges and the context action, including on non-Steam games.

The only GET is `https://store.steampowered.com/appreviews/<appid>?json=1&num_per_page=5`.
Expect Steam `success:1`, `query_summary` and optional `reviews`. Store only the
score description, positive/negative counts, rounded positive percentage and
up to three excerpts ranked by helpful votes. Strip HTML/BBCode markup, control
characters and script schemes. Limit each excerpt to 240 bytes at a UTF-8
boundary. Omit `reviews` when no excerpt survives. No author metadata.
A zero-review response supersedes old data and renders nothing.

`kv.set` uses `steam-reviews:<appid>`, `ttl_seconds:86400` and a write identity
derived from a compact digest of the canonical value. Supply `now_s` or `now_ms`
(Unix time) on refresh and UI calls for local expiry checks. Without a clock
the sandbox relies on broker TTL enforcement (`kv.get` omits expired values or returns
`expired:true`). Cache failures, malformed responses, HTTP 429 (`rate_limited`)
and 5xx (`http_error`) are not successful refreshes. No automatic retries.

## Presentation and verification

`ui.resolve` never fetches HTTP. `details.review-viewer` is the v1 theme slot
for ReviewViewer; `game.section` is accepted as an input alias, not a valid
manifest slot. Missing, expired or empty data collapses the section and
`game.badges`. `game.context_actions` exposes refresh for eligible games;
`settings.steam-reviews` describes the policy.

From this directory: `cat src/main.lua tests/test_steam_reviews.lua | lua5.1 -`.
For Blood `pkg/lua`, prepend `local only_case = N` to the concatenated chunk
and evaluate once per case with 500,000 steps, 16 MiB and depth 64. A selected
case returns `"1"` on success. Fixtures are synthetic, not a live Steam probe.

`http.request` expects `status_code` and a JSON object, JSON text or compact
Blood byte vector in `body`. JSON is limited to 64 KiB and 16 levels; compact
byte-vector envelopes to 32 KiB. More than 768 commas per envelope (after byte
expansion, including commas in text) returns `response_too_large`. VM limits
also apply. No partial payloads are cached.

MIT; see [LICENSE](LICENSE).

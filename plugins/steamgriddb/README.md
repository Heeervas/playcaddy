# SteamGridDB (`steamgriddb`)

First-party PlayCaddy pilot plugin for fetching high-resolution vertical covers, hero backdrops, and transparent game logos from the **SteamGridDB v2 API** over **Plugin Protocol v1** (`runtime = "lua"`).

## Capabilities & Safety
- **Sandboxed Lua 5.1:** Out-of-process execution via `playcaddy.exe --plugin-host` with zero filesystem, OS, socket, or FFI access.
- **Allowlisted HTTPS (`net:https`):** Restricted strictly to `www.steamgriddb.com` and `cdn2.steamgriddb.com`.
- **URL-Handle Media Imports (`media.import`):** Emits allowlisted HTTPS URL handles with deterministic `idempotency_key` and `replace_policy = "atomic_new_file"` — never base64 blobs, never direct file overwrites.
- **Zero Modal Dialogs:** Missing API keys, rate limits, and lookup progress are reported passively via `jobs.progress`.

## Artwork Selection & Ranking
1. **Game Resolution:** Direct lookup via `/api/v2/games/steam/<appid>` with automatic fallback to strict RFC 3986 percent-encoded `/api/v2/search/autocomplete/<query>`.
2. **Vertical Covers (`/grids`):** Excludes NSFW/epilepsy/humor by default, strongly prefers 3:4 and 2:3 (`600x900`) vertical covers over landscape banners, and ranks by community score.
3. **Hero Backdrops (`/heroes`):** Prefers high-resolution (`>=1920px`) landscape heroes ranked by community score.
4. **Transparent Logos (`/logos`):** Prefers transparent PNG logos over WebP ranked by community score.

## Protocol v1 Handlers
- `initialize`, `cancel`, `shutdown`
- `metadata.resolve` — Resolves game + ranks cover/hero/logo + dispatches `media.import`.
- `action.invoke` — Handles `steamgriddb.fetch_artwork`. The app sends `action_id` and `game_id`; name and AppID come from `games.query`.
- `job.run` — Handles `steamgriddb.fetch_artwork` and `steamgriddb.fetch_batch`.
- `ui.resolve` — Contributes declarative UI to `game.context_actions` and `settings.steamgriddb`.

An import counts only when the host confirms it. Games migrated from Playnite's Steam
library are looked up by AppID like any other Steam game.

## Limits
The host allows 10,000,000 Lua steps per call. A game with three full lists of 50
artworks costs about 632,000, with the API key in the request or in `kv`. A
`steamgriddb.fetch_batch` job holds at most 12 games (7.5 million steps) and refuses more.

## Tests
`tests/test_steamgriddb.lua` holds the unit tests and `tests/stress.lua` the largest
cases. From the repository root, `python3 tasks/wave-7/plugin_lua_tests.py` runs both
natively under the host's limits (set `BLOOD_CC` to a clang), and `--measure` prints
the numbers above. It also runs both plugins inside the app: the worker's own click
payload, the plugin host with its capability checks, and the slot renderer
(`tasks/wave-7/steam_host_tests.blood`).

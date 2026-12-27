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
- `action.invoke` — Handles `steamgriddb.fetch_artwork`.
- `job.run` — Handles `steamgriddb.fetch_artwork` and `steamgriddb.fetch_batch`.
- `ui.resolve` — Contributes declarative UI to `game.context_actions` and `settings.steamgriddb`.

## Limits
The host allows 500,000 Lua steps per call, and a popular game has three artwork
lists of 50 entries. After 20,000 bytes of replies, the remaining lists (or the
remaining games of a batch) go to a job, and the result says how many in `deferred`.
A request that carries its own `api_key` cannot be queued, because a key never goes
into the job table: it does everything in one call, and three full lists exceed the
budget. Store the key in `kv` instead. One list of 120 entries (78 KB) costs 472,696
steps.

## Tests
Run `src/main.lua` and then `tests/test_steamgriddb.lua` in one Lua 5.1 state. In
Blood's `pkg/lua` with the host's limits (500,000 steps, 16 MiB, depth 64), use one
VM per case and set the global `only_case` to its `run_test` name.

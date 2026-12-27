# Steam Library (`steam-library`)

First-party PlayCaddy pilot plugin implementing local Steam library discovery and Steam Web API / Storefront integration over **Plugin Protocol v1** (`runtime = "lua"`).

## Capabilities & Privacy
- **Sandboxed Lua 5.1:** Runs out-of-process via `playcaddy.exe --plugin-host` with zero OS/socket/FFI access.
- **Read-only Steam FS (`fs.read:steam`):** Parses `steamapps/libraryfolders.vdf` and `steamapps/appmanifest_<appid>.acf` without ever modifying Steam files.
- **Allowlisted HTTPS (`net:https`):** Restricted strictly to `api.steampowered.com`, `store.steampowered.com`, and official Steam media CDN hosts (`shared.fastly.steamstatic.com`, `cdn.akamai.steamstatic.com`, `shared.akamai.steamstatic.com`).
- **Playtime Safety:** Reports Steam Web API playtime as `playtime_baseline_s` (`playtime_merge_policy = "baseline_only_preserve_native"`) so native PlayCaddy session logs are never overwritten.
- **Zero Modal Dialogs:** All sync progress and warnings report passively through `jobs.progress`.

## Protocol v1 Handlers
- `initialize`, `cancel`, `shutdown`
- `library.sync` — Parses local VDF/ACF manifests + optional `IPlayerService/GetOwnedGames/v1/`, merges by numeric AppID, deduplicates unchanged titles via `kv.own`, and emits idempotent `games.propose` payloads with `steam://run/<appid>` play actions.
- `metadata.resolve` — Queries `store.steampowered.com/api/appdetails` and normalizes genres, developers, publishers, release date, Metacritic score, and optional URL-handle `media.import`.
- `action.invoke` — Supports `steam.sync`, `steam.scan_local`, `steam.open_store`, and `steam.verify_files`.
- `job.run` — Supports `steam.sync`, `steam.scan_local`, and `steam.metadata_refresh`.
- `ui.resolve` — Contributes declarative UI to `game.badges`, `game.context_actions`, and `settings.steam-library`.

## Limits
The host allows 500,000 Lua steps per call. Each page syncs 60 titles, or 40 when
the library has more than 100, and owns one fingerprint bucket in `kv`. A page
that leaves titles behind queues the next as a `steam.sync` job, unless the API
key came in the request: a key never goes into the job table. The summary also
carries `has_more` and `next_offset`.

| Measured with `tests/stress_pages.lua` | Steps, worst page |
| --- | --- |
| 60 titles, 72 KB reply with long escaped notes | 428,916 |
| 200 titles, 78 KB reply, first sync | 443,149 |
| 200 titles, 78 KB reply, every fingerprint stale | 466,623 |

- A `GetOwnedGames` reply over 84,000 bytes (about 210 titles) is refused with an
  error, because reading it would exhaust the budget and abort the call.
- Reading one `appmanifest_*.acf` costs about 12,700 steps, on every page. A local
  scan alone holds about 35 installed games; next to a 200-title web reply only
  two or three fit.

## Tests
Run `src/main.lua` and then `tests/test_steam_library.lua` in one Lua 5.1 state. In
Blood's `pkg/lua` with the host's limits (500,000 steps, 16 MiB, depth 64), use one
VM per case and set the global `only_case` to its `run_test` name.

For the step budget, load `src/main.lua` and `tests/stress_pages.lua` in one VM with
the same limits. Use `Vm.call` for `stress_prepare(60)`, `stress_prepare(200)` or
`stress_prepare(200, true)`, then `stress_page(offset, spare)`. It burns `spare` steps
first, so a pass proves the page costs less than 500,000 - `spare`. Every page
passes with 30,000 to spare.

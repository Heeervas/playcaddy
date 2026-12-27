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
A sync is one call: it scans the manifests once, reads the owned games once and
proposes every changed title. The host allows 10,000,000 Lua steps and 16 MiB per call.

| Installed + owned | Reply | Steps | Memory |
| --- | --- | --- | --- |
| 20 + 68 | 28 KB | 1.12 million | 1.0 MB |
| 100 + 1,000 | 416 KB | 9.23 million | 8.1 MB |
| 0 + 1,700 | 709 KB | 9.57 million | 10.2 MB |
| 242 + 0 | - | 8.49 million | 4.9 MB |

- The limit is 1,700 titles, and each installed game counts as seven more because
  its manifest is read too. That leaves room for 1,000 owned games beside 100
  installed ones. A larger library is refused with an error and nothing is synced
  from the web reply. Steps set this limit; one message (1 MiB) would hold about
  2,500 games, and memory about 2,700.
- `games.propose` requests are written out by hand because of memory: through
  `json_encode` they need about 20 KB per title.

## Tests
`tests/test_steam_library.lua` holds the unit tests and `tests/stress.lua` the largest
cases. From the repository root, `python3 tasks/wave-7/plugin_lua_tests.py` runs both
under the host's limits, and `--measure` prints the numbers above.

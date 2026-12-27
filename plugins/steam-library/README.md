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

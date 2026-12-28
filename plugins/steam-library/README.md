# Steam Library (`steam-library`)

First-party PlayCaddy pilot plugin implementing local Steam library discovery and Steam Web API / Storefront integration over **Plugin Protocol v1** (`runtime = "lua"`).

## Capabilities & Privacy
- **Sandboxed Lua 5.1:** Runs out-of-process via `playcaddy.exe --plugin-host` with zero OS/socket/FFI access.
- **Read-only Steam FS (`fs.read:steam`):** Parses `steamapps/libraryfolders.vdf` and `steamapps/appmanifest_<appid>.acf` without ever modifying Steam files. The app finds Steam's folder; without Steam on this PC the scan is left out.
- **Allowlisted HTTPS (`net:https`):** Restricted strictly to `api.steampowered.com`, `store.steampowered.com`, and official Steam media CDN hosts (`shared.fastly.steamstatic.com`, `cdn.akamai.steamstatic.com`, `shared.akamai.steamstatic.com`).
- **Playtime Safety:** Reports Steam Web API playtime as `playtime_baseline_s` (`playtime_merge_policy = "baseline_only_preserve_native"`) so native PlayCaddy session logs are never overwritten.
- **Zero Modal Dialogs:** All sync progress and warnings report passively through `jobs.progress`.

## Protocol v1 Handlers
- `initialize`, `cancel`, `shutdown`
- `library.sync` — Parses local VDF/ACF manifests + optional `IPlayerService/GetOwnedGames/v1/`, merges by numeric AppID, keeps when it ran and how many games there are for its card, deduplicates unchanged titles via `kv.own`, and emits idempotent `games.propose` payloads with `steam://run/<appid>` play actions.
- `metadata.resolve` — Queries `store.steampowered.com/api/appdetails` and normalizes genres, developers, publishers, release date, Metacritic score, and optional URL-handle `media.import`.
- `action.invoke` — Takes what the app sends, `action_id` and `game_id`, and finds the AppID through `games.query`. Supports `steam.sync`, `steam.scan_local`, `steam.open_store`, and `steam.verify_files`.
- `job.run` — Supports `steam.sync`, `steam.scan_local`, and `steam.metadata_refresh`.
- `ui.resolve` — Contributes declarative UI to `game.context_actions` and `settings.steam-library`.

## Rules
- **Steam games** are those whose source is `steam`, `steam-library` or Playnite's Steam
  library (`cb91dfc9-b977-43bf-8e70-55f46e410fab`, every migrated game).
- **Uninstalled** is reported only after a complete scan: `libraryfolders.vdf` read, every
  library listed, and every manifest valid (with `StateFlags`, and the AppID of its file name).
  Otherwise the install fields are left out, `local_scan_clean` is false and `warnings` says why.
- **A write counts** only when the host confirms it (`true`, `ok`, `accepted`, a new id...).
  A proposal it does not confirm keeps no fingerprint, so the next sync sends it again.
- **A library too large to sync** proposes and stores nothing.

## Limits
A sync is one call: it scans the manifests once, reads the owned games once and
proposes every changed title. The host allows 10,000,000 Lua steps and 16 MiB per call.

| Installed + owned | Reply | Steps | Memory |
| --- | --- | --- | --- |
| 20 + 68 | 28 KB | 1.14 million | 1.0 MB |
| 100 + 1,000 | 416 KB | 9.49 million | 8.4 MB |
| 0 + 1,620 | 676 KB | 9.74 million | 10.4 MB |
| 270 + 0 | - | 9.51 million | 5.5 MB |

- Steps set the limit, not the 1 MiB message or the memory. A sync may use 9.8 million:
  9,500 per manifest plus 26 per byte of it, and for the owned games 14.5 per byte or
  4,300 per title, whichever is more. That is 675,000 bytes of owned games (about 1,620)
  with nothing installed, or about 1,020 beside 100 installed ones. A larger library is
  refused with an error. Titles in the table are long and quoted; ordinary ones cost a
  fifth less.
- Every request is prepared before the first is sent. Preparing is nearly all of the
  cost, so a sync the host does stop for its steps has, in practice, proposed nothing.
- `games.propose` requests are written out by hand because of memory: through
  `json_encode` they need about 20 KB per title.
- The host's replies to them may differ in one number, the new record's id. Any other
  difference costs up to 1,600 steps per title and can stop a sync near the limit.

## Tests
`tests/test_steam_library.lua` holds the unit tests and `tests/stress.lua` the largest
cases. From the repository root, `python3 tasks/wave-7/plugin_lua_tests.py` runs both
natively under the host's limits (set `BLOOD_CC` to a clang), and `--measure` prints
the numbers above. It also runs both plugins inside the app: the worker's own click
payload, the plugin host with its capability checks, and the slot renderer
(`tasks/wave-7/steam_host_tests.blood`).

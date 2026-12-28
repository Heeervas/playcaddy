# Playnite credentials import v1

`AppRuntime.import_playnite_credentials(playnite_dir = "", overwrite = false)` reads a **closed, stable Playnite profile or snapshot**, never writes to it, and changes only the separately locked PlayCaddy profile. Pass a root or `ExtensionsData` itself. Only an omitted path searches `LOCALAPPDATA/Playnite` then `APPDATA/Playnite`. `source_dir` is the selected `ExtensionsData` directory; it is local metadata, not for logging.

Only fixed GUIDs are inspected. Reject linked source components; read only regular `config.json` files with a no-follow 2 MiB limit. Missing, malformed and empty values are ignored. No discovery, network requests, tool launches or sign-ins run during import.

| Playnite value (first nonempty wins) | PlayCaddy destination |
| --- | --- |
| SteamGridDB `ApiKey` or Extra Metadata Loader `SgdbApiKey` | `steamgriddb.api_key` |
| RAWG / MobyGames `ApiKey`, GG.deals `AuthenticationToken` | `rawg-metadata`, `mobygames-metadata`, `gg-deals` → `api_key` |
| Steam `UserId` (17 ASCII digits) | `steam-library.steam_id` and `success-story.steam_id` |
| `ExecutablePath` or `LudusaviExecutablePath` | `ludusavi.cli_path` (existing file only) |
| ScreenScraper `Username`, `Password` | `screenscraper-metadata.user`, `password` |

Each field is committed separately through Settings' `set_plugin_field`. API keys and passwords use `PluginKeys` and its Windows user/field binding, never plaintext storage. Existing fields are preserved unless the API caller opts into overwrite. Invalid IDs and unusable fields (including missing executables) are skipped. Missing/unsafe sources fail with `InvalidAction`; unavailable sealing fails with `Auth`. A later failure does not roll back earlier writes. Only complete imported Lua plugins not explicitly disabled are added to SQLite `plugins.enabled_plugins`; no worker consents change. Steam's API key and ScreenScraper developer credentials are not inferred.

`--import-playnite-creds [dir]` is an exclusive, non-overwriting action. The host must provide `PluginKeys` to `playcaddy.app.run_with_keys()`; `run()` without that service fails closed. Success prints only `summary_es()` and suggested store names. Failure, lock contention or unavailable DPAPI returns nonzero without handing off to another instance. Report items contain only plugin ID, field key and fixed label, never values.

`stores_to_signin` is a hint, not proof of an active session: Steam, Epic Games, GOG, EA, Xbox, Ubisoft Connect and Battle.net use `ConnectAccount: true`. Regular-file presence also counts for Steam (`keys.dat`), Epic Games (`tokens.json`) and Xbox (`xsts.json` or `login.json`); PlayStation uses only `token.json`. Token files are never opened. Sign in again or re-enter the Steam API key in Settings.

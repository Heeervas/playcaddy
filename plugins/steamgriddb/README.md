# SteamGridDB (`steamgriddb`)

First-party PlayCaddy pilot plugin for fetching high-resolution vertical covers, hero backdrops, and transparent game logos from the **SteamGridDB v2 API** over **Plugin Protocol v1** (`runtime = "lua"`).

## Capabilities & Safety
- **Sandboxed Lua 5.1:** Out-of-process execution via `playcaddy.exe --plugin-host` with zero filesystem, OS, socket, or FFI access.
- **Allowlisted HTTPS (`net:https`):** Restricted strictly to `www.steamgriddb.com` and `cdn2.steamgriddb.com`.
- **URL-Handle Media Imports (`media.import`):** Emits allowlisted HTTPS URL handles with deterministic `idempotency_key` and `replace_policy = "atomic_new_file"` — never base64 blobs, never direct file overwrites.
- **Zero Modal Dialogs:** Missing API keys, rate limits, and lookup progress are reported passively via `jobs.progress`.

## Artwork Selection & Ranking
A saved link to a page of SteamGridDB settles the game. Otherwise look up the Steam AppID first when available. Of games with one title, the year of the game decides. Autocomplete must match the complete title through the public `caddy.metadata` kit. If the original search yields no unique match, try the expanded franchise name once. Never use a different sequel or a partial match.

Ask SteamGridDB to exclude NSFW, humor and epilepsy-flagged images for all three roles, and reject any that still arrive. Covers must be vertical (request `600x900`, prefer 2:3), backgrounds must be landscape (prefer 16:9 or wider), and logos have no aspect restriction. Prefer static PNG/JPEG, the target shape, and official, alternate or white-logo styles. Within each tier the highest net votes (or score) win, then resolution and lowest ID. Flags and style labels come from SteamGridDB, not an inspection of the image.

## Protocol v1 Handlers
- `initialize`, `cancel`, `shutdown`
- `metadata.resolve` — Resolves game + ranks cover/hero/logo + dispatches `media.import`.
- `action.invoke` — Handles `steamgriddb.fetch_artwork`. The app sends `action_id` and `game_id`; name and AppID come from `games.query`.
- `job.run` — Handles `steamgriddb.fetch_artwork` and `steamgriddb.fetch_batch`.
- `ui.resolve` — Contributes declarative UI to `game.context_actions`.

An import counts only when the host confirms it. Games migrated from Playnite's Steam
library are looked up by AppID like any other Steam game.

## Limits
The host allows 10,000,000 Lua steps per call. A `steamgriddb.fetch_batch` job holds at most 12 games and refuses more.

## Tests
From the repository root, run `scripts/test.sh --plugins` to test with the app's Lua and public kit. See [tests/stress.lua](tests/stress.lua) for the separate stress cases and [Contributing](../../CONTRIBUTING.md) for the shared plugin test workflow.

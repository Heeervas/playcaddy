# PlayStation Library

PlayCaddy Protocol v1 Lua package for PSN played titles and trophy titles.
No filesystem access, launch capability, dialogs or plugin-held credentials.

## Sign-in and sync

Explicit `action.invoke` with `action: "playstation.auth"` calls `auth.request`
(grant `auth:playstation-library`) with the system browser and
`playcaddy://auth/playstation-library`. The broker handles NPSSO/OAuth, binds
its session to the provider on GETs and keeps credentials out of Lua. Sync
never opens sign-in.

Use `library.sync`, `job.run` with `kind: "playstation.sync"`, or `action.invoke`
with `action: "playstation.sync"`. By default request one page of each feed:

- `https://m.np.playstation.com/api/gamelist/v2/users/me/titles`
- `https://m.np.playstation.com/api/trophy/v1/users/me/trophyTitles`

Both use `limit=8` and the supplied nonnegative `offset` (default 0). Expect
`status_code:200` and `body` as JSON text, a decoded page or a small byte vector.
Check `next_played_offset` and `next_trophy_offset` for follow-up calls. No
automatic pagination. `sync_web_api:false` disables GETs. Supplying either page
as `played_json` or `trophy_json`, or both lists in `web_json`, is always
offline. Example:

```json
{"played_json":{"titles":[{"titleId":"CUSA12345","name":"Example","category":"ps4_game","playDuration":"PT2H3M4S","lastPlayedDateTime":"2025-01-01T10:00:00Z"}]},"trophy_json":{"trophyTitles":[{"titleId":"CUSA12345","npCommunicationId":"NPWR12345_00","trophyTitleName":"Example"}]}}
```

## Data and recovery

- `games.propose` patches by plugin and store ID. Join only by `titleId` or an
  explicit `npCommunicationId` link on this page. Trophy-only records without
  a link use the communication ID. Never match by name or infer installation.
- `platforms` maps PS3/PS4/PS5/Vita. `playDuration` accepts ordered whole days,
  hours, minutes and seconds (e.g. `P1D`, `P1DT2H` or `PT30M`).
  `playtime_baseline_s` is a baseline, never added to or substituted for native
  sessions. Missing/invalid times are omitted. Only actual played timestamps
  populate `last_activity`, not trophy updates.
- Only HTTPS `image.api.playstation.com` images become `cover_url`. When
  `games.propose` returns a positive `game_id`, request `media.import` with
  role `cover` and atomic replacement. No inline image data.
- `ok:false` can include successful work. Check `played_failed`, `trophy_failed`,
  `proposed`, `rejected` and `media_failed`. Retry the page using the same
  inputs; ordered content keys distinguish changes. `jobs.progress` is passive.
  Keep pages compact: 16 merged titles maximum, 64 KiB per JSON document,
  depth 16. The 500,000-step VM limit can bind first, especially for byte vectors.

`metadata.resolve` selects `store_game_id` from supplied data without writes.
`ui.resolve` returns settings, badges or a `playstation.refresh` action that
only proposes the selected ID from the requested page. Game slots and refresh
require exact `playstation` or `playstation-library` provenance via `source`,
`primary_source`, `source_plugin` or nested `game.plugin_id`.

## Offline checks

```sh
cat src/main.lua tests/test_playstation_library.lua | lua5.1 -
cat src/main.lua tests/test_playstation_page.lua | lua5.1 -
```

Run each chunk separately in Blood `pkg/lua` with synthetic responses. Live service
routes, account access and cover downloads are not verified. MIT; see [LICENSE](LICENSE).

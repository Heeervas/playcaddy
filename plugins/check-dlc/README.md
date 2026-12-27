# Check DLC

`check-dlc.check` (**Check DLCs**), `job.run` and `metadata.resolve` check one
base game. `library.sync` is inert. Pass a projected game or a `game_id` for a
broker lookup. Example:

```json
{"game":{"id":3,"primary_source":"steam-library","store_game_id":"42","installed_dlc":[11],"owned_dlc":[12,13]}}
```

A supported, explicit source (`primary_source`, `store` or `source`, Steam/GOG/Epic
with optional `-library`) and matching product ID are required. `plugin_id`
identifies a store only on a nested game or `sources[]` record, never on the
RPC envelope. The numeric library ID is **not** a product ID. Conflicting
claims fail before the HTTP request or cache read. Steam and GOG IDs are
positive decimal; Epic also permits ASCII letters, `_` and `-`. No credentials,
account lookup or purchase actions.

- Steam Store `appdetails` requests only `dlc`, keyed by the requested app ID.
  A successful response with `data: []` or `data: {}` means no DLC.
- GOG `products/<id>?expand=downloads,related_products` checks the returned ID
  and reads `expanded_dlcs`, `dlcs` or DLC records from `related_products`.
- Epic has no allowed catalog endpoint. Supply `available_dlc` locally on the
  game. Missing catalog data is an error, never a Steam/GOG fallback.

Ownership is the union of `owned_dlc` and `installed_dlc` on the game and in
`ownership:<store>:<product>:<game_id>` KV (e.g. `ownership:steam:42:3`). Use
arrays of store IDs or `{id:...}` records. Only distinct catalog entries count;
“unowned” means **not recorded locally**, not a verified account entitlement.
Successful checks store `owned`, `unowned`, `total` and source identity at
`status:<store>:<product>:<game_id>`. `game.badges` and `details.check-dlc`
(the v1 details slot for CheckDlc, not the unsupported `game.section`) recheck
identity and show the last successful counts without HTTP. `settings.check-dlc`
explains the sources. A 429 returns `rate_limited`; other non-200 statuses
return `http_error`. Failures don't replace earlier counts.

## Runtime and tests

Protocol v1 sandboxed Lua. Each JSON input is limited to 64 KiB and 16 levels;
project only needed fields to stay within the host's 500,000-step / 16 MiB
limits. Run offline from this directory as one Lua 5.1 chunk:

```sh
cat src/main.lua tests/test_check_dlc.lua | lua5.1 -
```

MIT; see [LICENSE](LICENSE).

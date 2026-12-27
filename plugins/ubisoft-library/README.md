# Ubisoft Connect Library

PlayCaddy Protocol v1 Lua package. The broker owns read-only discovery, HTTPS,
account sessions and launches. No installer commands, direct access or dialogs.

## Inputs and matching

Supply decoded Connect `configurations` and install manifest records as JSON,
not the raw launcher cache. Files can contain one record, an array, or lists
under `configurations`, `installs`, `installations`, `manifests` or `games`.
Example `library.sync` parameters:

```json
{"files":[{"path":"cache/configurations/a","content":{"configurations":[{"spaceId":"space-one","launchId":42,"name":"Example"}]}},{"path":"installs/a.json","content":{"gameId":42,"installDir":"D:/Games/Example"}}],"web_json":{"ownedGames":[{"spaceId":"space-one"}]}}
```

The account GET targets `https://public-ubiservices.ubi.com/v1/profiles/me/games`.
Supply `games`, `ownedGames` or `products` lists. An explicit space-to-launch
mapping joins the records on that page regardless of file order. Include the
mapping on subsequent pages to keep the launch ID stable. Without a mapping,
the space ID stands alone. No matching on title. Launch paths are built only
as `uplay://launch/<launch-or-space-id>/0`.

## Sync and recovery

- Use `library.sync`, `job.run` with `kind: "ubisoft.sync"`, or `action.invoke`
  with `action: "ubisoft.sync"`. By default `fs.read` requests scope `ubisoft`
  and package-defined patterns. Return `files` as above, or supply them directly.
  Contents and `web_json` may be JSON text or decoded records.
- `scan_local:false` disables discovery. `sync_web_api:true` opts into one
  provider-bound GET unless `web_json` was supplied. Return `status_code:200`
  and `body` (JSON text, decoded page or small byte vector). `metadata.resolve`
  selects `store_game_id` from `web_json` without writes or network access.
- `games.propose` is an additive patch keyed by plugin and store ID. Preserve
  omitted fields. Only positive local evidence can set installation fields;
  account data never clears them. Failed scans discard partial results.
  `ok:false` can include successful writes from the other source. Check
  `local_failed`, `web_failed`, `proposed` and `rejected`. Retry the page:
  byte-framed keys distinguish changed records. `jobs.progress` is best effort.
- Split input into compact pages (16 merged games maximum, 64 KiB per JSON
  document, depth 16). The VM's 500,000-step budget may bind first, especially
  for byte vectors. More than 16 merged games yields `page_too_large` before
  proposals. No automatic pagination or uninstall inference.

## Sign-in and UI

Explicit `ubisoft.auth` calls `auth.request` (manifest grant `auth:ubisoft-library`)
with the system browser and `playcaddy://auth/ubisoft-library`. Tokens stay with
the broker. Sync never opens sign-in. `ui.resolve` returns settings, badges
and context actions. A game needs exact `ubisoft` or `ubisoft-library` provenance
via `source`, `primary_source`, `source_plugin` or nested `game.plugin_id`.
Invoke `ubisoft.play` with the returned params and a distinct `request_id` per
click, reused only for retries. Caller-supplied launch paths are ignored.

## Offline checks

```sh
cat src/main.lua tests/test_ubisoft_library.lua | lua5.1 -
```

The same chunk runs in Blood `pkg/lua` with synthetic broker responses. This
does not verify live account routes, Windows installation discovery or URI
handlers. MIT; see [LICENSE](LICENSE).

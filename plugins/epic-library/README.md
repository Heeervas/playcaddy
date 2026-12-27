# Epic Games Library

Self-contained PlayCaddy Protocol v1 Lua package. The host owns JSON-RPC,
filesystem access, credentials, HTTPS and launching. No direct file access,
background sign-in, dialogs or executable UI callbacks.

## Sync one page

Use `library.sync`, `job.run` with `kind: "epic.sync"`, or `action.invoke`
with `action: "epic.sync"`. Example offline input:

```json
{"scan_local":false,"web_json":{"records":[{"catalogItemId":"A1","appName":"Example"}]},"catalog_json":{"A1":{"title":"Example"}}}
```

The local page contains `.item` files and optionally `LauncherInstalled.dat`.
`CatalogItemId` (or `InstallationList[].ItemId`) identifies the game. A complete
`.item` wins over the installation list. `DisplayName`, `InstallLocation`,
`InstallSize` and `LaunchExecutable` are local metadata. An app name alone is
not a catalog ID. Incomplete `.item` records are not installation evidence.
A complete `.item` requires a safe local install directory. Unsafe or
absolute launch executables are omitted.

For library data use `records` (`items`, `elements` or a bare array also work).
Optional `catalog_json` maps IDs to `{title,appName}`. The app name, not the
catalog ID, selects `com.epicgames.launcher://apps/<AppName>?action=launch&silent=true`.
Play requires `app_name` as well as `store_game_id`.

- By default request `fs.read` with scope `epic` and `patterns` from the
  package. Return `{"files":[{"path":"...","content":"..."}]}`, or supply
  `files` directly. JSON content may also be a decoded object. Set
  `scan_local:false` for a web-only page.
- Supply `web_json` as text or decoded JSON, or opt into one broker GET with
  `sync_web_api:true` (`status_code:200`, `body` JSON text, object or bytes).
  `metadata.resolve` selects `store_game_id` from a supplied page without writes.
- Send compact pages (at most 16 distinct games after merging, 64 KiB per JSON
  document, nesting depth 16). The host must split larger inputs; the VM's
  500,000-step limit can bind first, especially for byte vectors. No automatic
  pagination. Oversized merged pages return `page_too_large` before proposals.
- `games.propose` is a patch keyed by plugin and store ID. Local records win;
  the host must preserve omitted fields. No scan infers uninstall. On failed
  reads the other source may still contribute. Check `local_failed`,
  `web_failed`, `proposed` and `rejected`; `jobs.progress` is best effort.
  Retry the page after failure: each proposal has a compact key derived
  from its length-framed fields.

## Auth, UI and play

`action.invoke` with `action: "epic.auth"` calls `auth.request` (grant
`auth:epic-library`) for the system browser and `playcaddy://auth/epic-library`.
Only the broker handles tokens. `ui.resolve` returns settings, badges or
context actions. Game slots require exact `epic` or `epic-library` provenance
(`source`, `primary_source`, `source_plugin` or nested `game.plugin_id`),
not just an ID. Invoke `epic.play` with the returned params and a distinct
`request_id` per click; reuse it only for retries.

## Offline checks

```sh
cat src/main.lua tests/test_epic_library.lua | lua5.1 -
```

The same concatenated chunk runs in Blood `pkg/lua` with synthetic broker
responses. These checks do not establish live service routes, account access,
Windows discovery or installed URI handlers. See [LICENSE](LICENSE).

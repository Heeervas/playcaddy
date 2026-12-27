# EA App / Origin Library

Self-contained PlayCaddy Protocol v1 Lua package. The host owns JSON-RPC,
filesystem access, credentials, HTTPS and launching. No direct file access,
background sign-in, dialogs or executable UI callbacks.

## Sync one page

Use `library.sync`, `job.run` with `kind: "ea.sync"`, or `action.invoke`
with `action: "ea.sync"`. Example offline input:

```json
{"scan_local":false,"web_json":{"entitlements":[{"offerId":"OFFER:42","displayName":"Example","status":"ACTIVE"}]}}
```

Local files are `installerdata.xml` or `install.json`. The restricted XML
reader recognizes nested containers with simple text fields (`offerId`,
`displayName` or `gameTitle`, `installLocation` or `installDir`, `executable`).
It accepts a UTF-8 BOM, handles the five predefined entities and skips
comments. XML over 64 KiB fails the local scan. It is not a full
XML parser: no DTD, external entities, CDATA or mixed content in fields.
Only safe relative executables are retained as metadata. Unsafe install
locations fall back to `installDir`, then to the manifest parent if safe.

Web pages carry `entitlements`, `entitlement` or a bare array. Entries with
an explicit status must be `ACTIVE`; identity comes from `offerId`, `offerID`
or `productId`. Default play: `origin2://game/launch/?offerIds=<offerId>`.
A game with `launch_scheme: "ea"` requests `ea://launchgame/<offerId>` instead.

- By default request `fs.read` with scope `ea` and `patterns` from the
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

`action.invoke` with `action: "ea.auth"` calls `auth.request` (grant
`auth:ea-library`) for the system browser and `playcaddy://auth/ea-library`.
Only the broker handles tokens. `ui.resolve` returns settings, badges or
context actions. Game slots require exact `ea` or `ea-library` provenance
(`source`, `primary_source`, `source_plugin` or nested `game.plugin_id`),
not just an ID. Invoke `ea.play` with the returned params and a distinct
`request_id` per click; reuse it only for retries.

## Offline checks

```sh
cat src/main.lua tests/test_ea_library.lua | lua5.1 -
```

The same concatenated chunk runs in Blood `pkg/lua` with synthetic broker
responses. These checks do not establish live service routes, account access,
Windows discovery or installed URI handlers. See [LICENSE](LICENSE).

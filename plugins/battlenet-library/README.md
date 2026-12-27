# Battle.net Library

PlayCaddy Protocol v1 Lua package. The broker owns read-only discovery, HTTPS,
account sessions and launches. No installer commands, direct access or dialogs.

## Inputs and matching

Use a JSON summary export of `product.db` or Battle.net Agent records, not the
binary database. Supply one record, an array or a document with `products`,
`productInstall`, `installations` or `installs`. Text summaries accept one
`code|name|path`, `code|path` or `code=path` per line (tabs also work for pipes).
Example `library.sync` parameters:

```json
{"files":[{"path":"product.db","content":"PRO|Example|D:/Games/Example"},{"path":"Agent/a.json","content":{"productInstall":[{"productCode":"d3","settings":{"installPath":"D:/Games/Two"}}]}}],"web_json":{"games":[{"productCode":"Pro","name":"Example"}]}}
```

The account GET targets `https://account.battle.net/api/games`. Supply `games`,
`gameAccounts` or `products` lists. Matching is by product code, never title.
Known codes normalize to `Pro`, `D3`, `Fen`, `Hero`, `S2`, `WoW`, `WTCG`, etc.
Launch paths are built only as `battlenet://<code>`.

## Sync and recovery

- Use `library.sync`, `job.run` with `kind: "battlenet.sync"`, or `action.invoke`
  with `action: "battlenet.sync"`. By default `fs.read` requests scope `battlenet`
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

Explicit `battlenet.auth` calls `auth.request` (manifest grant `auth:battlenet-library`)
with the system browser and `playcaddy://auth/battlenet-library`. Tokens stay with
the broker. Sync never opens sign-in. `ui.resolve` returns settings, badges
and context actions. A game needs exact `battlenet` or `battlenet-library` provenance
via `source`, `primary_source`, `source_plugin` or nested `game.plugin_id`.
Invoke `battlenet.play` with the returned params and a distinct `request_id` per
click, reused only for retries. Caller-supplied launch paths are ignored.

## Offline checks

```sh
cat src/main.lua tests/test_battlenet_library.lua | lua5.1 -
```

The same chunk runs in Blood `pkg/lua` with synthetic broker responses. This
does not verify live account routes, Windows installation discovery or URI
handlers. MIT; see [LICENSE](LICENSE).

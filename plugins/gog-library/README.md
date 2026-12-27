# GOG Library

Self-contained PlayCaddy Protocol v1 Lua package. The host owns JSON-RPC,
filesystem access, credentials, HTTPS and launching. No direct file access,
background sign-in, dialogs or executable UI callbacks.

## Sync one page

Use `library.sync`, `job.run` with `kind: "gog.sync"`, or `action.invoke`
with `action: "gog.sync"`. Example offline input:

```json
{"scan_local":false,"web_json":{"products":[{"id":42,"title":"Example"}]}}
```

Each local `goggame-<id>.info` must agree with the positive decimal `gameId`.
The parent directory is the install location. A `primary` or `isPrimary` file
task in `playTasks` supplies `launch_executable` and `working_dir` (task or
file `workingDir`). Only safe relative paths are accepted. Unsafe primary
tasks are skipped; an unsafe manifest parent is omitted. Play opens the
Galaxy game view via `goggalaxy://openGameView/<id>`; it never executes a
manifest command.

Accepts `getFilteredProducts` pages with `products`, account `owned` or `games`
lists, or a bare array. IDs can be strings or safe positive JSON integers.
An ID-only patch omits the title rather than renaming an existing game.

- By default request `fs.read` with scope `gog` and `patterns` from the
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

`action.invoke` with `action: "gog.auth"` calls `auth.request` (grant
`auth:gog-library`) for the system browser and `playcaddy://auth/gog-library`.
Only the broker handles tokens. `ui.resolve` returns settings, badges or
context actions. Game slots require exact `gog` or `gog-library` provenance
(`source`, `primary_source`, `source_plugin` or nested `game.plugin_id`),
not just an ID. Invoke `gog.play` with the returned params and a distinct
`request_id` per click; reuse it only for retries.

## Offline checks

```sh
cat src/main.lua tests/test_gog_library.lua | lua5.1 -
```

The same concatenated chunk runs in Blood `pkg/lua` with synthetic broker
responses. These checks do not establish live service routes, account access,
Windows discovery or installed URI handlers. See [LICENSE](LICENSE).

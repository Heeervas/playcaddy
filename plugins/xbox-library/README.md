# Xbox Library

**Full Access / Trusted — disabled until explicitly approved in Settings →
Plugins & Permissions.** An external worker is needed for WinRT and local Gaming
Services inventory. Run headless with redirected stdio in the launcher's Job
Object (cleanup and resource limits, **not** a sandbox). The worker never
launches games, creates windows, opens a login dialog or accesses Playnite.

## Windows x64 package

Use an isolated Python 3.12 build environment with PyInstaller 6 and the four
Python/WinRT 3.2.1 projections below. From this directory:

```bat
py -3.12 -m pip install PyInstaller==6.16.0 winrt-Windows.Management.Deployment==3.2.1 winrt-Windows.ApplicationModel==3.2.1 winrt-Windows.Foundation==3.2.1 winrt-Windows.Foundation.Collections==3.2.1
py -3.12 -m PyInstaller --onedir --console --name xbox-library --specpath build --collect-all winrt src/worker.py
```

Keep `dist/xbox-library/` intact, including the native WinRT extensions. The
parent uses `CREATE_NO_WINDOW`, not `--windowed` (which disables stdio). Do not
commit build output. Offline Linux tests need only Python 3.11+:

```sh
python3 -B -m unittest discover -s tests -v
```

## Protocol v1 and data ownership

One UTF-8 NDJSON request per direction at a time (1 MiB frame limit). Call
`initialize` with `{"protocol":1}` first, then `shutdown` when done. Optional
`deadline_ms` is absolute Unix time. Answer nested `plugin:N` requests with
matching IDs, even when sending a `cancel` notification with the outer `id`
in params. No background tasks persist between calls. Hard limits are host-owned.

- `library.sync`, `job.run` and `action.invoke` (`action:"xbox-library.sync"`)
  default to local only. Options: `local` boolean, `history` (`off`, `titlehub`
  or explicitly selected third-party `xbl.io`), optional positive `job_id` for
  passive `jobs.progress`. Result: `proposed`, `local`, `local_errors`, `history`.
- The adapter reads the current user's `PackageManager` inventory, bounded
  AppxManifest.xml and optional MicrosoftGame.config, plus the 64-bit HKLM
  `SOFTWARE\Microsoft\GamingServices\PackageRepository\Root` installation
  subkeys. It recognizes game category/extension, Xbox Live protocol, config
  or Gaming Services evidence, not every Store application. Layouts without
  these markers may be missed. Failures are counted; surviving rows remain.
- Only local evidence yields `installed:true` and a launch descriptor.
  `explorer.exe` has one `shell:AppsFolder\<family>!<app>` argument. The host
  must resolve the system executable, not search PATH. Title-only registry
  entries use `ms-xbl-<titleId>://` with eight lowercase hexadecimal digits
  (decimal 255 → `ms-xbl-000000ff://`) and retain valid Store IDs as `product_id`.
  A matching WinRT title takes precedence, with registry name and product ID
  as fallbacks. Core's URI allowlist does not admit the title-only scheme;
  leave it inactive rather than bypass launch policy. Registry commands and
  remote launch strings are ignored.
- `games.query` by `store:"xbox-library"` must return `games` with `store`,
  `store_id`, `installed`, and known `title_id`, `family`, `product_id` aliases.
  `games.propose` supplies `mode:"upsert"`, `store`, `games` and a content-based
  `idempotency_key`; acknowledge with `{"ok":true}`. Merge by identity, not
  title. Omitted fields and missing rows mean **unchanged**. History cannot
  uninstall a game or replace its launch action. Scans never infer removals.
- Only explicit `action.invoke` with `action:"xbox-library.sign-in"` calls
  `auth.request` for `xbox-library` with `playcaddy://auth/xbox-library`.
  Core owns browser/PKCE, callback validation, DPAPI and host-bound credentials.
  `http.request` GETs expect `status_code` and `body` (JSON text, bytes or
  object). History expects `titles` with `titleId` and `name`. For
  `auth_provider:"xbox-library"` the broker must use Xbox authorization **only**
  on TitleHub; OpenXBL uses a separate `api_key_ref:"xbl.io"` for a host-bound
  X-Authorization key, never the Xbox token. No redirects,
  credential forwarding or fallback between providers. No credentials in RPC
  results. `metadata.resolve` uses a 12-character Store `product_id` and checks
  the returned Display Catalog product ID before returning a name.
  History reports `off`, `ok`, `auth_required` (401/403), `rate_limited` (429),
  `server_error` (5xx), `http_error` (other non-200 responses) or `unavailable`
  (bad response or broker rejection). Failed history marks progress partial
  without discarding local results. Catalog faults carry the same reasons.
- `ui.resolve` takes a manifest `slot` and `store:"xbox-library"` for game slots.
  Returns declarative badges or actions, never callbacks.

**Integration limits:** The broker authorizes these method names and scopes;
that alone does not provide the response schemas, authenticated GET adapter,
live Windows inventory or service compatibility. Tests use synthetic data.
The requested `xbl.io` URL is a legacy endpoint; [current OpenXBL docs](https://api.xbl.io/)
list `api.xbl.io`, a different host not granted here. Verify on Windows and with
approved service accounts before release.

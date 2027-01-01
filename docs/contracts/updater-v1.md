# PlayCaddy release updater v1

Core checks and stages; it does not install, launch processes, open windows or request focus. Settings and the Windows restart helper are separate consumers.

## Channel and check

`app.update_preferences()` reads and `app.save_update_preference(change)` writes through the existing SQLite `settings(key, value_json)` transaction. `updater.channel` is `"stable"` (also the default on missing/invalid data) or `"main"`. Selecting a channel clears `updater.last_checked_at`; a successful check sets it to a UTC RFC 3339 string. `updater.skipped_version` is an exact manifest version, or `""` to clear. It suppresses only that offer.

On the library worker, start `app.check_for_updates()` and poll the handle with the installed version and app until `Some(UpToDate | Available | Skipped | Error)`. Only pass the manifest from `Available` to `app.download_update`; poll that handle with the trusted installation directory and app until staged or failed. Discard terminal handles; cancel outstanding ones on shutdown or preference changes. Use passive Activity messages.

- **stable**: GitHub `GET /repos/Heeervas/playcaddy/releases/latest`, published non-draft, non-prerelease `v?MAJOR.MINOR.PATCH` (optional build metadata). Compare SemVer precedence, ignoring build metadata.
- **main**: `GET /repos/Heeervas/playcaddy/releases?per_page=30`, newest non-draft prerelease tagged `main-YYYYMMDD-<7–40 hex>` (also `YYYY-MM-DD`). One build per day; a SHA is not a sequence number. Switching channels offers the selected channel's release without comparing unrelated version schemes.

## Manifest and integrity

`ReleaseManifest` contains `version` (stable strips `v`), `channel`, `tag` (`tag_name`), `published_at`, `notes` (`body` or empty), and one `.exe` asset's `asset_name`, `download_url` (`browser_download_url`), `byte_size` and `sha256`.

Use the WinHTTP queue without credentials. Only the fixed API requests use `api.github.com` (2 MiB, 10 s, no redirects). Asset GETs and up to three absolute redirects must stay under `https://github.com/Heeervas/playcaddy/`, `https://objects.githubusercontent.com/`, or `https://release-assets.githubusercontent.com/`; other CDNs and other `*.githubusercontent.com` subdomains fail closed. Repository asset links must match `releases/download/<tag>/<name>`. Limit requests to 60 s per hop, 64 KiB for checksums and the declared size (1 byte to 64 MiB) for the executable.

Require `digest: "sha256:<64 hex>"`. Only an absent/null digest permits fetching the same release's `SHA256SUMS.txt`: exactly one `<64 hex>  <name>` or `<64 hex> *<name>` line for the executable. Never substitute the checksum asset's own digest. SHA-256 checks integrity against the GitHub release, not independent publisher identity.

## Publication and Windows swap plan

1. Serialize writers per trusted, access-controlled install directory. Use fixed sibling names, never names from JSON. Write `PlayCaddy.exe.staging` atomically, read it back bounded without following links and verify size and SHA-256. Remove it on failure; a digest mismatch reports `SHA-256 hash mismatch`.
2. Rename to `PlayCaddy.exe.pending`, then atomically publish `update-pending.json` (`version`, `channel`, `byte_size`, `sha256`) **last**. Marker failure rolls back the binary. Never replace a committed pair. `app.pending_update` removes orphans and rechecks the pair, preferences and installed version; corrupt or obsolete pairs are discarded, not applied.
3. On next launch or explicit **Reiniciar para aplicar**, PlayCaddy copies its running executable to a fixed sibling helper (`PlayCaddy.updater.exe`) and runs `--apply-update <pid> --relaunch` (forwarding safe launch flags such as `--data-dir`, `--locale`, and `--fullscreen`). The helper waits passively for `<pid>` to exit, holds exclusive install ownership (`update-pending` lock), reverifies the pending bytes immediately before replacement, and uses Windows `ReplaceFileW` with a same-volume backup (`PlayCaddy.exe.bak`). It probes the replaced executable (`--version` with a bounded timeout), restores the backup and removes the marker on failed verification, and retires the marker, backup, and leftover helper after successful startup. No forced exit or live executable overwrite.

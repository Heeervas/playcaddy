# PlayCaddy — Executable Validation Contract

Sole authority for executable validation commands, smoke checks, and performance gates. Commands are added/promoted only after real smoke verification.

## Toolchain & Versions (Pinned)
- **Blood:** `v0.0.25` (`x86_64-pc-windows-msvc` on `pc-alberto`; `linux-x86_64` at `~/.local/blood/blood` for parallel worktree checks)
- **Blood `pkg/ui` & `pkg/ui/tokens`:** `anomalyco/blood` commit `8a1f6ff2cd1cddc17dabda696ec56e62a014d1c7`
- **C11 Shims Compiler:** `clang 23.1.3` + `lld-link 23.1.3` + Windows 10 SDK `10.0.19041.0` + MSVC `14.29.30133`
- **Importer (.NET):** `.NET 8.0 SDK` (`8.0.417` verified on `pc-alberto`)

## Gate IDs & Commands

### `G-HYGIENE` (Landing queue hygiene — status: `active` via `wheelsdown.toml`)
- `wheelsdown land <branch> --check --json`: verifies ancestry, `git diff --check`, forbids `.db/.sqlite/.exe/.dll/.pdb`, and validates `plugins/*/plugin.toml` and `themes/*/theme.toml` schemas.

### `G-BLOOD-CHECK` (Blood compile, typecheck & test — status: `verified`)
- Windows (`pc-alberto`): `blood check` && `blood test`
- Linux, every commit: `scripts/test.sh` (check, lint, the whole program for Linux and for Windows without its C, compiled-in themes match the shipped ones, whole VM suite in parallel groups). It skips tests tagged `db_native`, `gui_native`, `plugin_native` and `lua_native`, which need a native build.
- After changing a plugin or its kit: `scripts/test.sh --plugins` (each plugin's own `tests/*.lua`, in the app's Lua, with a stand-in for the app).

### `G-UI-PHOTO` (every UI screen, on the PC — status: `verified`)
- `scripts/win-ui.sh shot SCENES OUTDIR`: release build on `pc-alberto`, replays the scenes offscreen on the real library, brings back the pictures with layout and contrast findings, frame times and private memory. It opens no window. Open every picture: it proves looks, not borderless, controller or sustained frame time.

### `G-SHIMS-SMOKE` (Windows C11 ABI shims — status: `verified` 42/42, 0 failed / 0 skipped)
- Windows (`pc-alberto`, Session 1): `powershell -ExecutionPolicy Bypass -File core/winhost/shims/build_smoke.ps1` + `smoke_shims.exe` against real `VideoMicrotrailer.mp4` and `https://api.github.com/zen`.

### `G-IMPORTER-TEST` (C# LiteDB Importer unit & reconciliation — status: `verified` 25/25)
- Windows (`pc-alberto`): `dotnet test importer/PlayCaddy.Import.Tests/PlayCaddy.Import.Tests.csproj`

### `G-SPIKE0-A` (Gate A — Blood `pkg/ui` 2K@144Hz + `bsqlite` FTS5/WAL interchange — status: `verified`)
- Verified on `pc-alberto` (2560×1440 @ 144 Hz, 100 real covers, 3,412 virtualized games):
  - `p50 = 4.17 ms`, `p95 = 4.50 ms`, `p99 = 4.78 ms`, `max = 4.97 ms`, `over_6.9ms = 0/240`
  - Post-scroll idle WS: `110.2 MB`; cold start (20 covers): `457 ms`
  - Real C# `Microsoft.Data.Sqlite` ↔ Blood `bsqlite` interchange on 3,423-game DB (`journal=wal`, FTS5 `rowid = games.id`, `ROLLBACK`, `COMMIT`, C# readback verified).

### `G-SPIKE0-B` (Gate B — Media Foundation, XInput, Lua `--plugin-host`, WinHTTP SSRF/TLS, DPAPI, Job Object — status: `verified`; WASAPI/WebView2/live-launch deferred to W1/W3)
- Verified on `pc-alberto`: 42/42 C shim checks (`0 failed, 0 skipped`) + out-of-process NDJSON JSON-RPC 2.0 `--plugin-host` round-trip.

### `G-SPIKE0-C` (Gate C — Read-Only LiteDB Snapshot Export & Reconciliation — status: `verified`)
- Verified on `pc-alberto` against Alberto's real closed Playnite (`3,423/3,423` games, `0` errors, `guid_match_rate = 1`, exact 1:1 across all 17 LiteDB DBs, idempotent rerun `0` duplicates, hardlink + copy-on-replace + reparse-point safety verified).

### `G-PERF-FINAL` (Wave 7 Release Gates — status: `planned`)
- 30-min sustained trailer-download stress test: `0` modal dialogs, `0` unsolicited foreground focus steals, instant cancellation, UI responsive at 2K@144Hz (`p99 <= 6.9 ms`), locale-independent `WorkingSetPrivate <= 120 MB`, `0` residual WebView2 processes.

# PlayCaddy — Executable Validation Contract

Sole authority for executable validation commands, smoke checks, and performance gates. Commands are added/promoted only after real smoke verification.

## Toolchain & Versions (Pinned)
- **Blood:** `v0.0.28` (`x86_64-pc-windows-msvc` on Windows; `linux-x86_64` at `~/.local/blood/blood` for parallel worktree checks)
- **Blood `pkg/ui` & `pkg/ui/tokens`:** `anomalyco/blood` commit `c3b7430d145ebedb7248e0b92a86780d14c8c211` (`v0.0.28`)
- **C11 Shims Compiler:** `clang 23.1.3` + `lld-link 23.1.3` + Windows 10 SDK `10.0.19041.0` + MSVC `14.29.30133`
- **Importer (.NET):** `.NET 8.0 SDK` (`8.0.417` verified on Windows)

## Gate IDs & Commands

### `G-HYGIENE` (Landing queue hygiene — status: `active` via `wheelsdown.toml`)
- `wheelsdown land <branch> --check --json`: verifies ancestry, `git diff --check`, forbids `.db/.sqlite/.exe/.dll/.pdb`, and validates `plugins/*/plugin.toml` and `themes/*/theme.toml` schemas.

### `G-QUALITY-POLICY` (Changed-code deterministic quality policy — status: `active`)
- Policy & vendored schema: `.agents/quality.yaml` + `.agents/schemas/quality-policy-v1.schema.json` (`core_source_v1` across all changed files, `python_ast_v1` on Python TrustedWorkers/scripts, `file_size` report on `core/**`, `ui/**`, `plugins/**`).
- Validate policy (from `builder-assurance` skill directory):
  `python3 "$BUILDER_ASSURANCE_DIR/scripts/validate_quality_policy.py" .agents/quality.yaml`
- Measure changed code against `main`:
  `python3 "$BUILDER_ASSURANCE_DIR/scripts/quality_gate.py" --repo . --base "$(git merge-base main HEAD)" --scope all --policy-from worktree`

### `G-BLOOD-CHECK` (Blood compile, typecheck & test — status: `verified`)
- Windows: `blood check` && `blood test`
- Linux, every commit: `scripts/test.sh` (check, lint, the whole program for Linux and for Windows without its C, compiled-in themes match the shipped ones, whole VM suite in parallel groups). It skips tests tagged `db_native`, `gui_native`, `plugin_native` and `lua_native`, which need a native build.
- After changing a plugin or its kit: `scripts/test.sh --plugins` (each plugin's own `tests/*.lua`, in the app's Lua, with a stand-in for the app).

### Windows Pre-Deploy E2E Smoke (mandatory before deployment; Windows verification pending)

Run from the checkout root in 64-bit Windows PowerShell against the **staged release**. Set `$stage`, `$build` and `$copy` to the package directory, build output and a **disposable, populated copy of a closed profile**. Never use the live profile or link its database. Mark only the copy:

```powershell
New-Item -ItemType File -Path (Join-Path $copy '.playcaddy-bench')
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\win-e2e-smoke.ps1 -InstallDir $stage -BenchDataDir $copy -BuildDir $build -RepoDir . -Interactive
```

Require exit 0. The script checks the Microsoft-signed x64 loader and actual runtime, help, stray `PlayCaddy*.exe` duplicates under `-BuildDir` (excluding `$stage\PlayCaddy.exe`), and native WebView contracts and on-disk WAL refresh (`-RepoDir`, frozen Blood dependencies). Both optional directories should be supplied for release evidence. Blood 0.0.25 may match no `webview` titles; only then the script selects the test file directly.

Use `-Interactive` on an approved 2560×1440 @ 144 Hz desktop for the windowed benchmark. Omitting it measures headless work only, **not GPU presentation**. Both require 60 frames, frame and loop p99 ≤ 6,900 µs and sampled private working set ≤ 120 MiB. This smoke does not replace sustained `G-PERF-FINAL`.

### `G-UI-PHOTO` (every UI screen, on Windows — status: `verified`)
- `scripts/win-ui.sh shot SCENES OUTDIR`: builds a release on `PLAYCADDY_WIN_HOST`, replays the scenes offscreen using the test profile in `PLAYCADDY_WIN_DATA`, and returns the pictures with layout and contrast findings, frame times and private memory. It opens no window. Open every picture: it proves looks, not borderless, controller or sustained frame time.

### `G-SHIMS-SMOKE` (Windows C11 ABI shims — status: `verified` 42/42, 0 failed / 0 skipped)
- Windows (interactive session): `powershell -ExecutionPolicy Bypass -File core/winhost/shims/build_smoke.ps1` + `smoke_shims.exe` against real `VideoMicrotrailer.mp4` and `https://api.github.com/zen`.

### `G-IMPORTER-TEST` (C# LiteDB Importer unit & reconciliation — status: `verified` 25/25)
- Windows: `dotnet test importer/PlayCaddy.Import.Tests/PlayCaddy.Import.Tests.csproj`

### `G-SPIKE0-A` (Gate A — Blood `pkg/ui` 2K@144Hz + `bsqlite` FTS5/WAL interchange — status: `verified`)
- Verified on Windows (2560×1440 @ 144 Hz, 100 real covers, virtualized game grid):
  - `p50 = 4.17 ms`, `p95 = 4.50 ms`, `p99 = 4.78 ms`, `max = 4.97 ms`, `over_6.9ms = 0/240`
  - Post-scroll idle WS: `110.2 MB`; cold start (20 covers): `457 ms`
  - Real C# `Microsoft.Data.Sqlite` ↔ Blood `bsqlite` interchange on the test database (`journal=wal`, FTS5 `rowid = games.id`, `ROLLBACK`, `COMMIT`, C# readback verified).

### `G-SPIKE0-B` (Gate B — Media Foundation, XInput, Lua `--plugin-host`, WinHTTP SSRF/TLS, DPAPI, Job Object — status: `verified`; WASAPI/WebView2/live-launch deferred to W1/W3)
- Verified on Windows: 42/42 C shim checks (`0 failed, 0 skipped`) + out-of-process NDJSON JSON-RPC 2.0 `--plugin-host` round-trip.

### `G-SPIKE0-C` (Gate C — Read-Only LiteDB Snapshot Export & Reconciliation — status: `verified`)
- Verified on Windows against a snapshot taken with Playnite closed (all games reconciled, `0` errors, `guid_match_rate = 1`, exact 1:1 across all 17 LiteDB DBs, idempotent rerun `0` duplicates, hardlink + copy-on-replace + reparse-point safety verified).

### `G-PERF-FINAL` (Wave 7 Release Gates — status: `planned`)
- 30-min sustained trailer-download stress test: `0` modal dialogs, `0` unsolicited foreground focus steals, instant cancellation, UI responsive at 2K@144Hz (`p99 <= 6.9 ms`), locale-independent `WorkingSetPrivate <= 120 MB`, `0` residual WebView2 processes.

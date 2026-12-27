# Wave 0 (Spike 0) — Raw Verification Receipts (`pc-alberto`, 2026-12-27)

Host: `DESKTOP-CBH3RJF` (`pc-alberto`, Windows build `10.0.26300.0`, AMD Ryzen 5 5600 6C/12T, AMD Radeon RX 9070 XT, 31.9 GB RAM).
Toolchain pinned & verified: `blood 0.0.25 (#02fef4fd, store vintage #e480e909)`, `clang 23.1.3`, `LLD 23.1.3`, `Windows 10 SDK 10.0.19041.0`, `MSVC 14.29.30133`, `.NET SDK 8.0.417`.

## Gate A — Blood `v0.0.25` Native D3D12 UI (`tasks/spike-0/ui/`) @ 2560×1440 / 144 Hz
- `pkg/ui` & `pkg/ui/tokens` pinned to `anomalyco/blood` commit `8a1f6ff2cd1cddc17dabda696ec56e62a014d1c7` (fixes SDK `10.0.19041` D3D12 COM signature `#7103` + adds DComp Acrylic `#6400`).
- `blood pkg lock` + `blood check` + `blood build spike0_ui.main -o spike0_ui_2k.exe`: **ok, 0 errors**.
- Interactive Session 1 D3D12 benchmark at **2560×1440 (`2544×1353` physical)** with **100 distinct real Playnite covers**, pre-blurred backdrop (computed once, not per-frame), DComp Acrylic toolbar, responsive breakpoint columns, 3,412 virtualized games, 15 warmup + 240 measured real `KeyIn.Down` scroll frames:
  - **`p50 = 4.17 ms`, `p95 = 4.50 ms`, `p99 = 4.78 ms`, `max = 4.97 ms`, `over_6.9ms = 0/240`** (31% below 6.9 ms 144 Hz budget).
  - Post-scroll idle Working Set: **`110.2 MB`** (vs ~884 MB Playnite = 8.0× less RAM).
  - Cold start (20 covers): **`457 ms`** (`< 1.0 s`; 100 covers decoded synchronously took `1,255 ms`, addressed in W1 via async bounded LRU LOD cache).

## Gate A/C Interchange — Real C# `Microsoft.Data.Sqlite` ↔ Blood `bsqlite` + FTS5 + WAL
- `tasks/spike-0/runtime/` (`blood check` ok, `blood test` 1/1 passed, `blood build` 0 warnings/0 errors).
- Caught & fixed real `bsqlite` FTS5 DDL incompatibility during Spike 0: `bsqlite` rejects column modifiers like `UNINDEXED` (`fts5.blood:717`); migrated `game_fts` to `CREATE VIRTUAL TABLE game_fts USING fts5(title, sort_title)` using implicit `rowid = games.id`.
- Executed against the real 53.16 MB `playcaddy.sqlite` produced by `playcaddy-import.exe` from Alberto's full 3,423-game Playnite library:
  - Blood `spike0_runtime_v5.exe --verify-sqlite C:\Users\Alberto\playcaddy-spike0\real-import-test\playcaddy.sqlite`:
    `SQLITE_INTERCHANGE_PASS (journal=wal, games=3423, sample='FIFA 17', playtime_s=4190884, fts5_query='FIFA', fts5_hits=16, rollback=ok, commit=ok)` (`EXIT=0`).
  - C# `Microsoft.Data.Sqlite` readback after Blood commit:
    `CSHARP_READBACK: games=3423 game_fts=3423 blood_interchange="ok_from_bsqlite" rolled_back_count=0`.

## Gate B — Out-of-Process Lua `--plugin-host` & Windows C11 ABI Shims (`shims/windows/`)
- **Out-of-process `--plugin-host` (`tasks/spike-0/runtime/main.blood`):**
  - Verified real NDJSON JSON-RPC 2.0 round-trip over stdio: `initialize` (`protocol:1, runtime:"lua", sandboxed:true`), allowed broker call (`ok:g1:7200`), denied undeclared domain (`CAPABILITY_DENIED`), infinite loop inside `pcall` killed (`script exceeded maximum execution steps`), clean `shutdown` (`EXIT=0`).
- **Windows C11 ABI shims (`shims/windows/`):**
  - Compiled with `clang --target=x86_64-pc-windows-msvc -std=c11 -O2 -Wall -Wextra -Werror -D_WIN32_WINNT=0x0A00 -fuse-ld=lld`: **0 warnings, 0 errors**.
  - Interactive Session 1 smoke test against real `VideoMicrotrailer.mp4` (`630x354`, 29.97fps, 6.01s) and `https://api.github.com/zen`: **`0 failed, 0 skipped, EXIT=0` (42/42 checks)**:
    - WinHTTP Schannel TLS HTTP 200, plaintext rejected, redirects unconditionally disabled (`301` + `Location` returned unfollowed to broker), **12/12 SSRF private/loopback/IPv6/link-local targets denied (`PC_ERR_NET_DENIED = -16`)**.
    - DPAPI current-user protect/unprotect round-trip + wrong-entropy rejection.
    - Job Object (`ui_limits=1`) + hidden desktop `PlayCaddyWorkers`: malicious focus-stealing child (`WS_EX_TOPMOST` + 20× `SetForegroundWindow`) → **`foreground stolen=0`**.
    - XInput dynamic load (`guide button available=1`).
    - NTFS hardlink survival on source delete + `playcaddy://` HKCU URI scheme register/remove/reject-invalid.
    - Media Foundation software + hardware D3D11 (`d3d11=1`) 2-phase 100-cycle leak/plateau checks: both **PASS** (software batch 2 `+2.5 MB`, `+50 KB/cycle <= 80`, handles `532 -> 532`; hardware batch 2 `+3.0 MB`, `+61 KB/cycle <= 80`, handles `1198 -> 1223`).

## Gate C — .NET 8 Playnite Importer (`importer/`)
- `dotnet test importer/PlayCaddy.Import.Tests/PlayCaddy.Import.Tests.csproj`: **25/25 PASSED** (3 s, 0 errors; `SafePath` reparse/junction rejection, staged `import.staging/` DB+media reconciliation before atomic publish, `reconciliation.failed.json` preserving published DB on failure, `AreSamePhysicalFile` hardlink detach + SHA-256 verification in `--mode copy`, `ExtensionsData` parsed strictly from staged copy, `game_fts` FTS5 rebuild).
- **Real full-library migration against Alberto's closed Playnite (`C:\Users\Alberto\AppData\Local\Playnite`):**
  - Pass 1 (`--mode hardlink`): `Imported 3423 of 3423 games with 0 errors and 2 warnings` (`EXIT=0`, `ELAPSED_MS=224459`).
  - Pass 2 (idempotency rerun): `Imported 3423 of 3423 games with 0 errors and 2 warnings` (`EXIT=0`, `ELAPSED_MS=172224`, `0` duplicates).
  - Pass 3 (post-FTS5-rowid fix): `Imported 3423 of 3423 games with 0 errors and 2 warnings` (`EXIT=0`, `ELAPSED_MS=178843`).
  - `reconciliation.json`: `ok: true`, `errors: []`, `guid_match_rate: 1`, exact 1:1 counts across all 17 LiteDB DBs (3,423 games, 62 platforms, 95 genres, 2,052 tags, 18 categories, 2,250 companies, 722 series, 15 sources, 76 features, 1 region, 20 ageratings, 12 completionstatuses, 13 filterpresets, 2 emulators, 3 importexclusions, 2 scanners, 0 tools).

## Explicitly Deferred to Wave 1 / Wave 3 Verification (Logged Transparently)
- `pkg/audio` SFX + background-mute live WASAPI verification (W3 Fullscreen audio).
- On-demand WebView2 teardown (`0` residual processes) live auth test (W1 `core/auth` + W4 store auth).
- End-to-end game launch + clean focus return + physical XInput gamepad navigation (W1 `core/launch` + W3 Fullscreen).
- Locale-independent Private Working Set reporting via `Win32_PerfRawData_PerfProc_Process.WorkingSetPrivate` in W1/W2 perf harness (Windows Spanish localized PerfCounter name broke `\Process(...)\Working Set - Private` in Spike 0).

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

## Gate B — Interactive Streaming `--plugin-host` & Windows C11 ABI Shims (`shims/windows/`)
- **Interactive streaming `--plugin-host` (`tasks/spike-0/runtime/main.blood`):**
  - Replaced `read_all_bytes` with incremental `std.sys.Stdio.read_in` newline streaming; verified over a real bidirectional PowerShell pipe (`StandardInput.WriteLine` + `Flush` + `StandardOutput.ReadLineAsync` awaited BEFORE sending each subsequent line, stdin remaining open):
    - `RPC_STEP_1={"jsonrpc":"2.0","id":1,"result":{"protocol":1,"runtime":"lua","sandboxed":true}}`
    - `RPC_STEP_2={"jsonrpc":"2.0","id":2,"result":{"value":"ok:g1:7200"}}`
    - `RPC_STEP_3={"jsonrpc":"2.0","id":3,"error":{"code":-32001,"message":"LUA_ERR:CAPABILITY_DENIED: host not in manifest network allowlist"}}`
    - `RPC_STEP_4={"jsonrpc":"2.0","id":4,"error":{"code":-32001,"message":"LUA_ERR:script exceeded maximum execution steps"}}`
    - `RPC_STEP_5={"jsonrpc":"2.0","id":5,"result":{"ok":true}}`
    - `INTERACTIVE_RPC_EXITED=True EXIT_CODE=0`
- **Windows C11 ABI shims (`shims/windows/`):**
  - Compiled with `clang --target=x86_64-pc-windows-msvc -std=c11 -O2 -Wall -Wextra -Werror -D_WIN32_WINNT=0x0A00 -fuse-ld=lld`: **0 warnings, 0 errors**.
  - Total checks in `smoke_shims.c` full Session 1 execution path: **45 checks**.
  - **Prior Session 1 run on identical `win_platform.c` (before `smoke_shims.c` recompile changed binary hash under host `FortFirewallSvc`):** `0 failed, 0 skipped, EXIT=0` — verified WinHTTP Schannel TLS HTTP 200 (`https://api.github.com/zen`), 4-byte limit (`PC_ERR_TOO_LARGE`), plaintext rejected (`PC_ERR_INVALID_ARG`), and redirects disabled (`https://www.github.com/` returned `301` + `Location` unfollowed).
  - **Post-tightening Session 1 run (`smoke_shims.c` strict `status == PC_ERR_DENIED`, `--iterations 200` against real `VideoMicrotrailer.mp4` `630x354`, 29.97fps, 6.01s):**
    - `42 passed, 3 failed, 0 skipped` — all 3 failures were outbound HTTPS (`http.get`, `http.limit`, `http.redirect_not_followed`) returning `os_error=12029`, diagnosed via raw Winsock probe (`tcp connect 20.250.119.72:443 -> wsaerr=10013 WSAEACCES`) to host `FortFirewallSvc` blocking newly-recompiled executables until approved (whereas `WinHttp.WinHttpRequest.5.1` in PowerShell and `curl.exe` returned `200 OK`; `win_platform.c` was unchanged).
    - All **12/12 SSRF private/loopback/IPv6/link-local targets** (`127.0.0.1`, `169.254.169.254`, `10.0.0.1`, `172.16.0.1`, `192.168.0.1`, `0.0.0.0`, `[::1]`, `[::]`, `[::ffff:7f00:1]`, `[fe80::1]`, `[fc00::1]`, `localhost`) passed with strict **`PC_ERR_DENIED` (`status=-16`, `os_error=0`)**.
    - DPAPI current-user protect/unprotect round-trip + wrong-entropy rejection: **PASS**.
    - Job Object (`ui_limits=1`) + hidden desktop `PlayCaddyWorkers` blocking focus-stealing child (`WS_EX_TOPMOST` + 20× `SetForegroundWindow`): **`window created=1, foreground stolen=0` (PASS)**.
    - NTFS hardlink survival on source delete, `playcaddy://` HKCU URI scheme register/remove/reject-invalid, XInput dynamic load (`guide button available=1`): **PASS**.
    - Media Foundation hardware D3D11 (`d3d11=1`, 200 cycles): **PASS** (`batch 2 +3,108 KB`, `+31 KB/cycle <= 80`, handles `1136 -> 1138`; earlier 100-cycle run `+64 KB`, `+1 KB/cycle`, handles `1139 -> 1140`).
    - Media Foundation software fallback (`d3d11=0`, 200 cycles): **PASS** on run 1 (`batch 1 +26,732 KB`, `batch 2 -808 KB`, `-8 KB/cycle`, handles `461 -> 461`); note Windows's software H.264 MFT (`msmpeg2vdec.dll`) allocates a one-time ~25 MB internal pool lazily (occasionally falling into batch 2 as seen in a second run with `handles 467 -> 465`), with zero handle leak.

## Gate C — .NET 8 Playnite Importer (`importer/`)
- `dotnet test importer/PlayCaddy.Import.Tests/PlayCaddy.Import.Tests.csproj`: **28/28 PASSED** (`Con error: 0, Superado: 28, Omitido: 0, Total: 28`, 3 s):
  - Covers `SafePath` reparse/junction rejection, staged `import.staging/` DB+media reconciliation before publish, `reconciliation.failed.json` preserving published DB on failure, `AreSamePhysicalFile` hardlink detach in `--mode copy`, SHA-256 content equality (`Same_size_and_timestamp_changed_extension_json_is_republished`), transactional `MediaLinker.Publish` + `Rollback` (`Failed_publish_rolls_back_media_and_preserves_previous_database`), failed-rollback recovery backup preservation & non-destructive rerun guard (`Failed_rollback_preserves_staging_backups_and_surfaces_error`), `ExtensionsData` parsed strictly from staged copy, and `game_fts` FTS5 `rowid` rebuild.
- **Real full-library migration against Alberto's closed Playnite (`C:\Users\Alberto\AppData\Local\Playnite`):**
  - Pass 1 (`--mode hardlink`): `Imported 3423 of 3423 games with 0 errors and 2 warnings` (`EXIT=0`, `ELAPSED_MS=224459`).
  - Pass 2 (idempotency rerun): `Imported 3423 of 3423 games with 0 errors and 2 warnings` (`EXIT=0`, `ELAPSED_MS=172224`, `0` duplicates).
  - Pass 3 (post-FTS5-rowid fix): `Imported 3423 of 3423 games with 0 errors and 2 warnings` (`EXIT=0`, `ELAPSED_MS=178843`).
  - `reconciliation.json`: `ok: true`, `errors: []`, `guid_match_rate: 1`, exact 1:1 counts across all 17 LiteDB DBs (3,423 games, 62 platforms, 95 genres, 2,052 tags, 18 categories, 2,250 companies, 722 series, 15 sources, 76 features, 1 region, 20 ageratings, 12 completionstatuses, 13 filterpresets, 2 emulators, 3 importexclusions, 2 scanners, 0 tools).

## Explicitly Deferred to Wave 1 / Wave 3 Verification (Logged Transparently)
- `pkg/audio` SFX + background-mute live WASAPI verification (W3 Fullscreen audio).
- On-demand WebView2 teardown (`0` residual processes) live auth test (W1 `core/auth` + W4 store auth).
- End-to-end game launch + clean focus return + physical XInput gamepad navigation (W1 `core/launch` + W3 Fullscreen).
- Locale-independent Private Working Set reporting via `Win32_PerfRawData_PerfProc_Process.WorkingSetPrivate` in W1/W2 perf harness.
- DNS-rebinding & proxy-resolution hardening (`win_platform.h:56–59`), resized viewport column sync, destination containment revalidation at publish, and per-open D3D11 assertion in MF endurance tests (tracked as W1 watch items).

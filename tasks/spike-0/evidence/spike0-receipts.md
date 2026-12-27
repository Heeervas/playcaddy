# Wave 0 (Spike 0) — Raw Verification Receipts (`pc-alberto`, 2026-12-27)

Host: `DESKTOP-CBH3RJF` (`pc-alberto`, Windows 10/11 build 26300, Ryzen 5 5600 6C/12T, AMD Radeon RX 9070 XT, 31.9 GB RAM).
Toolchain pinned & verified: `blood 0.0.25 (#02fef4fd, store vintage #e480e909)`, `clang 23.1.3`, `LLD 23.1.3`, `Windows 10 SDK 10.0.19041.0`, `MSVC 14.29.30133`, `.NET SDK 8.0.417`.

## Gate A — Blood `v0.0.25` Native D3D12 UI (`tasks/spike-0/ui/`) + Runtime (`tasks/spike-0/runtime/`)
- `pkg/ui` pinned to `anomalyco/blood` commit `8a1f6ff2cd1cddc17dabda696ec56e62a014d1c7` (includes SDK `10.0.19041` fix `#7103` + DComp Acrylic `#6400`).
- `blood pkg lock`: 12 verified deps (`ui: ffi (13 c_sources, 20 libs)`), exit 0.
- `blood check` & `blood build spike0_ui.main -o spike0_ui.exe`: `ok`, exit 0.
- `blood test` & `blood build spike0_runtime.main -o spike0_runtime.exe`: `ok` (1/1 passed), exit 0.
- Runtime execution (`spike0_runtime.exe`):
  - `LUA_SANDBOX_PASS (broker=ok, allowlist_deny=ok, no_io_os=ok, infinite_loop_killed=ok)`
  - `BSQLITE_PASS (wal=ok, tx=ok, query_rows=1)`
- Interactive Session 1 D3D12 benchmark (`spike0_ui.exe --bench 180` with 20 real Playnite covers, 3,412 virtualized grid entries, real `KeyIn.Down` scroll per frame):
  - `SPIKE0_READY cold_ms=457 real_covers=20 total_games=3412` (**< 1.0 s pass**)
  - `SPIKE0_BENCH frames=180 presented=180 avg_us=4357 max_us=12322 over_6.9ms=6` (**4.36 ms avg, 96.7% <= 6.9 ms before memo/blur cache**)
  - `MEM_MB: max_priv=213 last_priv=178 max_ws=115 last_ws=87.3 EXIT=0` (**87.3 MB WS vs 884 MB Playnite = 10.1x less RAM**; note private committed includes D3D12 driver commit — track Private Working Set counter in W1/W2 harness).

## Gate B — Windows C11 ABI Shims (`shims/windows/`)
- Compiled with `clang --target=x86_64-pc-windows-msvc -std=c11 -O2 -Wall -Wextra -Werror -D_WIN32_WINNT=0x0A00 -fuse-ld=lld`: **0 warnings, 0 errors**.
- Interactive Session 1 smoke test against real `VideoMicrotrailer.mp4` (`630x354`, 29.97fps, 6.01s) and `https://api.github.com/zen`:
  - `[PASS] http.get` (WinHTTP Schannel TLS HTTP 200, 39 bytes, `os_error=0`), `[PASS] http.limit`, `[PASS] http.plaintext_rejected`
  - `[PASS] dpapi.protect`, `[PASS] dpapi.round_trip` (246 sealed bytes), `[PASS] dpapi.wrong_entropy`
  - `[PASS] worker.spawn` (`ui_limits=1`), `[PASS] worker.stdio` (`desktop=PlayCaddyWorkers`), `[PASS] worker.exit_code`, `[PASS] worker.kill_on_close`
  - `[PASS] worker.spawn_focus_thief` & `[PASS] worker.focus` (`window created=1, foreground stolen=0`)
  - `[PASS] hardlink` (`survives source delete=1`), `[PASS] uri_scheme` (`playcaddy://` HKCU register + remove + invalid rejected)
  - `[PASS] xinput.poll` (`guide button available=1`)
  - `[PASS] video.hardware` (`d3d11=1`, 180 frames decoded, seek OK)
  - `[PASS] video.hardware_leaks` (100 open/read/close cycles: `errors=0`, `RSS 92676 -> 81344 KB`, `private 93984 -> 83088 KB`, `handles 1194 -> 1197`)
  - **Known open finding (`video.software_leaks`):** In software-only fallback (`d3d11=0`), 100 cycles showed `handles 528 -> 528` (0 handle leaks) but `private 6620 -> 32144 KB` (+25.5 MB, >16 MB threshold). Needs investigation/fix in W1 (likely MF software H.264 MFT internal cache or `IMFSourceReader` flush), while primary hardware D3D11 path passed cleanly (`-10.9 MB`).

## Gate C — .NET 8 Playnite Importer (`importer/`)
- `dotnet test importer/PlayCaddy.Import.Tests/PlayCaddy.Import.Tests.csproj`: **16/16 PASSED** (4.30 s, 0 errors; expected NuGet warning `NU1904` on LiteDB 4.1.4 typed-deserialization CVE — mitigated because `PlayniteReader` uses `BsonDocument` dynamic reads only).
- Verified behaviors on Windows NTFS: synthetic 17-DB LiteDB v4 full import, reconciliation failure detection on lost game, idempotent reruns (`0` duplicates), `CreateHardLinkW` media survival on source deletion, copy-on-replace preserving source bytes, `ExtensionsData` deep copy (never hardlinked), lifetime playtime kept separate from session history.
- **Pending operational step:** Run against Alberto's live Playnite snapshot once Playnite (`PID 29228`) is briefly closed (currently locked by running Playnite).

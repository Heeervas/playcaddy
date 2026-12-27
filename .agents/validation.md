# PlayCaddy — Executable Validation Contract

Sole authority for executable validation commands, smoke checks, and performance gates. Commands are added/promoted only after real smoke verification.

## Toolchain & Versions (Pinned)
- **Blood:** `v0.0.25` (`x86_64-pc-windows-msvc` on `pc-alberto`)
- **Importer (.NET):** `.NET 8.0 SDK` (`8.0.417` verified on `pc-alberto`)

## Gate IDs & Commands

### `G-BLOOD-CHECK` (Blood compile, typecheck & lint — status: `pending_toolchain`)
- Windows (`pc-alberto`): `blood check` && `blood lint` && `blood test`

### `G-IMPORTER-TEST` (C# LiteDB Importer unit & reconciliation — status: `ready_after_scaffold`)
- Windows (`pc-alberto`): `dotnet test importer/PlayCaddy.Import.Tests`

### `G-SPIKE0-A` (Gate A — Blood `pkg/ui` 2K@144Hz + `bsqlite` + RAM — status: `pending`)
- Pass criteria on `pc-alberto` (2560×1440 @ 144 Hz, release build):
  - Native compilation & execution without compiler patches
  - 3,412 representative records + real Playnite covers + blurred backdrop
  - Cold start `< 1.0 s`
  - Post-scroll idle private working set `<= 120 MB` (stretch `80 MB`; GPU VRAM reported separately)
  - Sustained scroll frame budget `p99 <= 6.9 ms` (missed presents reported)
  - `bsqlite` WAL, transactions, FTS5 & SQLite interchange verified

### `G-SPIKE0-B` (Gate B — Media Foundation, XInput, Audio, Lua Isolation, WinHTTP, Auth — status: `pending`)
- Pass criteria on `pc-alberto`:
  - Real `VideoMicrotrailer.mp4` playback via Media Foundation C shim (100 clip switches, zero memory leak, frame budget intact)
  - XInput controller nav + game launch + clean focus return
  - `pkg/audio` SFX + background mute verified
  - Out-of-process `playcaddy.exe --plugin-host` Lua JSON-RPC round-trip + undeclared capability denial + crash/hang recovery via Job Object
  - Brokered WinHTTP HTTPS request + `playcaddy://` deep-link + on-demand WebView2 teardown (`0` residual processes)

### `G-SPIKE0-C` (Gate C — Read-Only LiteDB Snapshot Export & Reconciliation — status: `pending`)
- Pass criteria on `pc-alberto` (against a **copy**, never live Playnite DB):
  - All 17 LiteDB files parsed cleanly
  - Exact game count, GUIDs, lookup joins, installed flags, playtime totals, and representative `ExtensionsData` reconciled with `0` unexplained losses
  - Idempotent rerun produces `0` duplicates
  - NTFS hardlink survival on source delete + copy-on-replace verified

### `G-PERF-FINAL` (Wave 7 Release Gates — status: `planned`)
- 30-min sustained trailer-download stress test: `0` modal dialogs, `0` unsolicited foreground focus steals, instant cancellation, UI responsive at 2K@144Hz.

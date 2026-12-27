# Task: Wave 0 — Spike 0 (Blood v0.0.25 Feasibility, Platform Shims & LiteDB Migration Proof)

- **Classification:** `risk high · size T3 (M+) · novelty P2/P3`
- **Authority:** Authorized by Alberto (2026-12-27). Private GitHub repo `Heeervas/playcaddy` bound to `origin`; landing via `wheelsdown`.
- **Prior art:** Playnite (`JosefNemec/Playnite`, LiteDB/WPF/CEF), Pegasus Frontend (`mmatyas/pegasus-frontend`), Heroic (`HeroicGamesLauncher`), Blood `v0.0.25` (`anomalyco/blood` — **GO_BLOOD verified**), FTLC `v0.4.27` (`rysana-os/ftlc` — rejected for Windows GUI: POSIX-only, no `<windows.h>`, no DLLs).
- **Parent Plan:** [docs/change-brief.md](../../docs/change-brief.md)
- **Raw Receipts:** [evidence/spike0-receipts.md](evidence/spike0-receipts.md)

## Objective
Falsify the highest-risk technical assumptions on `pc-alberto` (Ryzen 5 5600, RX 9070 XT, 31.9 GB RAM, Windows 10/11 26300, 2K@144Hz) before committing Wave 1–7 swarm effort.

## Gates & Disjoint Ownership
| Gate | Owner / Builder | Exclusive Write Surface | Independent Reviewer | Status |
|---|---|---|---|---|
| **0.0 Toolchain** | Coordinator (Neon High) | `pc-alberto` user tools (`%LOCALAPPDATA%\Programs\Blood`, LLVM, Win10 SDK) | Receipts logged in `evidence/` | `done` |
| **Gate C (Import)** | Opus High | `importer/` | Astra XHigh (`--fast`) | `verified` (25/25 unit + 3,423/3,423 live + idempotent) |
| **Gate A (UI + DB)** | Neon High | `tasks/spike-0/ui/`, `tasks/spike-0/runtime/` | Astra XHigh (`--fast`) | `verified` (2K@144Hz `p99=4.78ms`, `0/240 >6.9ms`, C#↔`bsqlite` FTS5/WAL/rollback/commit PASS) |
| **Gate B (Shims + Lua)** | Opus High + Neon High | `shims/windows/`, `tasks/spike-0/runtime/` | Astra XHigh (`--fast`) | `verified` (42/42 shim checks `0 failed / 0 skipped`, `--plugin-host` NDJSON JSON-RPC PASS) |

## Live Checkpoint
- **2026-12-27 13:30 CET:** All 7 blockers raised by Astra XHigh's initial `FIX_BEFORE_LAND` review fixed and verified on `pc-alberto`, including real `bsqlite` FTS5 `rowid` compatibility caught & fixed during full 3,423-game interchange testing.
- **Next step:** Commit fixes on `feat/spike-0`, run `wheelsdown land feat/spike-0 --check --json`, run final Astra XHigh `--fast` independent re-review for `GO_BLOOD` sign-off, land via `wheelsdown land feat/spike-0 --json`, and launch the 4-worktree Wave 1 swarm.

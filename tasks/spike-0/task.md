# Task: Wave 0 — Spike 0 (Blood v0.0.25 Feasibility, Platform Shims & LiteDB Migration Proof)

- **Classification:** `risk high · size T3 (M+) · novelty P2/P3`
- **Authority:** Authorized by Alberto (2026-12-27). Local/private repo only; no remote push.
- **Prior art:** Playnite (`JosefNemec/Playnite`, LiteDB/WPF/CEF), Pegasus Frontend (`mmatyas/pegasus-frontend`), Heroic (`HeroicGamesLauncher`), Blood `v0.0.25` (`anomalyco/blood` — adopted, spike-gated), FTLC `v0.4.27` (`rysana-os/ftlc` — rejected for Windows GUI: POSIX-only, no `<windows.h>`, no DLLs).
- **Parent Plan:** [docs/change-brief.md](../../docs/change-brief.md)

## Objective
Falsify the highest-risk technical assumptions on `pc-alberto` (Ryzen 5 5600, RX 9070 XT, 31.9 GB RAM, Windows 10/11 26300, 2K@144Hz) before committing Wave 1–7 swarm effort. **Stop-on-first-failure** triggers the documented Rust fallback (preserving SQLite schema, C# importer, JSON-RPC v1, Lua plugins, themes, C shims, and Flow Launcher plugin unchanged).

## Gates & Disjoint Ownership
| Gate | Owner / Builder | Exclusive Write Surface | Independent Reviewer | Status |
|---|---|---|---|---|
| **0.0 Toolchain** | Coordinator (Neon High) | `pc-alberto` user tools (`%LOCALAPPDATA%\Programs\Blood`, LLVM, Win10/11 SDK) | Receipts logged in `evidence/` | `in_progress` |
| **Gate C (Import)** | Opus High | `importer/` | Astra XHigh | `pending` |
| **Gate A (UI + DB)** | Neon High | `tasks/spike-0/ui/` | Astra XHigh | `pending` |
| **Gate B (Shims + Lua)** | Opus High + Neon High | `shims/windows/`, `tasks/spike-0/platform/`, `tasks/spike-0/runtime/` | Astra XHigh | `pending` |

## Live Checkpoint (Replace on milestone)
- **2026-12-27 12:25:** Repo initialized (`main`), official Blood `v0.0.25` skill downloaded to `.agents/skills/blood/`. Windows probe confirmed `.NET 8.0.417 SDK`, `choco`, `scoop`, `VS 2019 BuildTools`, `IS_ADMIN: True`, and `LiteDB.dll` loads cleanly; installing LLVM/Clang + Windows 10 SDK + Blood `v0.0.25` on `pc-alberto` next.
- **Next falsifiable check:** `blood --version`, `clang --version`, `lld-link --version`, and `blood test` + `blood build` of a hello-world exe on `pc-alberto`.
- **Open blocker to check:** `Playnite.DesktopApp.exe` (PID 29228) currently locks `library\games.db`; checking file-share mode before asking Alberto to close Playnite for 5s snapshot.

# Task: Wave 2 — Usable Desktop (`CustomNovaX`), Theme Editor, Settings, WinShim & Full Integration

- **Classification:** `risk high · size T3 (M+) · novelty P2`
- **Authority:** Authorized by Alberto (2026-12-27); Wave 1 (19 packages, 76/76 VM tests, 0 lint findings) landed on `main` at `444f42a`.
- **Parent Plan:** [docs/change-brief.md](../../docs/change-brief.md)

## Disjoint 4-Worktree Parallel Ownership
| Track | Branch | Builder | Exclusive Write Surface | Independent Reviewer |
|---|---|---|---|---|
| **W2-1** | `feat/w2-desktop-shell` | **Opus High** | `ui/desktop/` | **Astra XHigh (`--fast`)** |
| **W2-2** | `feat/w2-theme-editor-settings` | **Neon High** | `ui/theme-editor/`, `ui/settings/` | **Astra XHigh (`--fast`)** |
| **W2-3** | `feat/w2-windows-ffi-bridge` | **Opus High** | `core/winshim/`, `shims/windows/webview2/` | **Astra XHigh (`--fast`)** |
| **W2-4** | `feat/w2-app-integration` | **Astra High (`--fast`)** | `core/app/`, `ui/app/`, `tests/integration/` | **Opus High** (or **Neon High**) |

## Rules
- Root `workspace.blood`, `package.lock`, and `core/model/` are pre-locked on `main` before branching. Builders NEVER edit root manifests or sibling tracks' directories.
- Each builder verifies locally via `~/.local/blood/blood check`, `blood lint`, and `blood test --engine vm`, commits on its branch, and lands via `wheelsdown land <branch> --json` after cross-family review.
- After all 4 tracks land, Coordinator verifies native Windows `playcaddy.exe` on `pc-alberto` against Alberto's real 3,423-game `playcaddy.sqlite` + visual critique with **Neon High + 2× Hydrogen High**.

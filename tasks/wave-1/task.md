# Task: Wave 1 — PlayCaddy Core & UI Foundation (4 Parallel Worktrees)

- **Classification:** `risk high · size T3 (M+) · novelty P2`
- **Authority:** Authorized by Alberto (2026-12-27); Wave 0 (Spike 0) landed on `main` at `2979bf0` (`GO_BLOOD`).
- **Parent Plan:** [docs/change-brief.md](../../docs/change-brief.md)

## Disjoint 4-Worktree Parallel Ownership
| Track | Branch | Builder | Exclusive Write Surface | Independent Reviewer |
|---|---|---|---|---|
| **W1-1** | `feat/w1-core-db-library` | **Opus High** | `core/db/`, `core/library/`, `core/launch/`, `core/sessions/` | **Astra XHigh (`--fast`)** |
| **W1-2** | `feat/w1-jobs-plugins-broker` | **Astra High (`--fast`)** | `core/jobs/`, `core/auth/`, `core/plugins/`, `core/ipc/`, `core/diagnostics/` | **Opus High** |
| **W1-3** | `feat/w1-renderer-theme-engine` | **Opus High** | `ui/theme-engine/`, `ui/navigation/`, `ui/components/`, `ui/renderer/`, `themes/` | **Astra XHigh (`--fast`)** |
| **W1-4** | `feat/w1-media-scanners-app` | **Astra High (`--fast`)** | `core/media/`, `core/scanners/`, `ui/activity-drawer/`, `ui/locales/`, `core/app/` | **Opus High** |

## Rules
- Root `workspace.blood`, `package.lock`, and `core/model/` are owned by Coordinator and pre-locked on `main` before branching. Builders NEVER edit root manifests or sibling tracks' directories.
- Each builder verifies locally in its own worktree via `~/.local/blood/blood check` and `~/.local/blood/blood test --engine vm`.
- Every branch is cross-family reviewed and landed onto `main` + `origin/main` via `wheelsdown land <branch> --json`.
- After all 4 tracks land, Coordinator integrates `core/app/` and verifies native Windows build + smoke on `pc-alberto`.

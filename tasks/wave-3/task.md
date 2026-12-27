# Task: Wave 3 — Fullscreen (`Aniki ReMake`), 5 Pilot Plugins & Enhanced Flow Launcher (Contract v1 Freeze)

- **Classification:** `risk high · size T3 (M+) · novelty P2`
- **Authority:** Authorized by Alberto (2026-12-27); Wave 2 (25 packages, 232/232 VM tests, 0 lint findings) landed on `main` at `2699696`.
- **Parent Plan:** [docs/change-brief.md](../../docs/change-brief.md)

## Disjoint 4-Worktree Parallel Ownership
| Track | Branch | Builder | Exclusive Write Surface | Independent Reviewer |
|---|---|---|---|---|
| **W3-1** | `feat/w3-fullscreen-aniki` | **Neon High** | `ui/fullscreen/` | **Astra XHigh (`--fast`)** |
| **W3-2** | `feat/w3-pilots-steam` | **Neon High** | `plugins/steam-library/`, `plugins/steamgriddb/` | **Astra XHigh (`--fast`)** |
| **W3-3** | `feat/w3-pilots-hltb-dups` | **Astra High (`--fast`)** | `plugins/hltb/`, `plugins/duplicate-hider/` | **Neon High** |
| **W3-4** | `feat/w3-flow-plugin` | **Opus High** | `plugins/flow-exporter/`, `flow-launcher-plugin/` | **Astra XHigh (`--fast`)** |

## Goal
Dogfood Plugin Protocol v1 strictly across 5 real pilot plugins (zero private hooks), ship the console-first `Aniki ReMake` Fullscreen shell with SFX/OST audio & mute-in-background, deliver the mandatory enhanced C# Flow Launcher plugin (`!fav`, `!installed`, HLTB, playtime, live IPC + atomic fallback), freeze Contract v1, and verify live on `pc-alberto`.

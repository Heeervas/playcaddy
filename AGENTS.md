# PlayCaddy — Project Governance & Agent Rules

Profile: product

## Product Intent & Architecture Authority
- **Product:** Standalone, local-first, ultra-lightweight Windows game launcher replacing Playnite (Desktop `CustomNovaX`-inspired + Fullscreen `Aniki ReMake`-inspired) over ONE native GPU renderer, ONE SQLite/bsqlite DB, ONE declarative Theme Engine, and independent `/plugins/<slug>/` mini-packages.
- **Primary language/compiler:** Blood `v0.0.28` (`x86_64-pc-windows-msvc`), gated by Spike 0; **fallback:** Rust keeping the exact same contracts, SQLite schema, importer, Lua plugins, themes, Windows C shims, and Flow Launcher plugin.
- **Canonical design brief:** [docs/change-brief.md](docs/change-brief.md).
- **Blood skill (pinned repo reference):** [.agents/skills/blood/SKILL.md](.agents/skills/blood/SKILL.md) (plus `references/{language,errors,packages,traps}.md`). Read before writing or building any `.blood` code.

## Memory
Read order on entry:
1. `AGENTS.md` (this file — durable rules & read routes; never put mutable status here)
2. `STATE.md` (current snapshot: authority, active wave, blockers, latest evidence)
3. `.agents/validation.md` (sole executable validation & performance gate command owner)
4. Active task record, when present: `tasks/<task-id>/task.md` (sole plan, checkpoint, and evidence owner). `tasks/` is local-only, gitignored and held by the task owner. Keep public instructions and tests independent of it.
5. Contracts: `docs/contracts/{plugin,theme,import,flow,updater}-v1.md`
6. Spotted patterns / lessons: [docs/SPOTTED-PATTERNS.md](docs/SPOTTED-PATTERNS.md) (read before planning, building, or reviewing; add new repeatable anti-patterns with fix commits; global preferences live in `samsk` outside this repo)

## Non-Negotiable Engineering Invariants
0. **Speed & 144 Hz fluidity is Feature #1 — never trade it away:** Homepage, tab switches, filtering, and game scrolling must feel instantaneous (`p99 ≤ 6.9 ms` at 2560×1440 @ 144 Hz). Keep static screens 100% paint-only on hover (`fast_hover` — zero `v.hover_within`, zero `pressed_opacity`/`hover_opacity`, zero unconditional `Scene.invalidate()`/`mark_dirty()`), never run synchronous SQLite/disk I/O on the UI frame loop, and treat any perceived lag or hover/scroll rebuild regression as a P0 blocker.
1. **Zero focus theft & zero modal plugin dialogs:** Plugins have NO window/modal dialog API. All background work reports to the passive Activity Drawer. Worker/child processes run under Windows Job Objects + headless/hidden desktop containment.
2. **One plugin protocol, zero in-process third-party code:** All plugins communicate via JSON-RPC 2.0 over stdio (`lua` sandboxed out-of-process via `playcaddy.exe --plugin-host`, or explicitly trusted external workers). First-party plugins use the exact same public API — zero private hooks.
3. **Zero permanent Chromium & zero unaudited TLS:** Use WinHTTP/Schannel + Windows DPAPI for HTTPS/credentials. Auth prefers system default browser + `playcaddy://auth/<provider>` deep links; on-demand WebView2 is destroyed immediately after token capture (`0` idle processes).
4. **Never mutate Playnite's files:** Migration is one-way read-only from a snapshot. NTFS hardlinks are permitted ONLY for immutable media (`library\files`, `ExtraMetadata`), and any subsequent media replacement MUST write a new file + atomic rename. `ExtensionsData` is always deep-copied.
5. **Responsive & DPI-aware from minute 1:** Logical viewport breakpoints (`<900`, `900–1439`, `1440–2099`, `≥2100`), fluid units, and 2560×1440 @ 144 Hz (`p99 ≤ 6.9 ms`).
6. **Self-contained `/plugins/<slug>/` packages:** Every plugin owns its own `plugin.toml`, `src/`, `tests/`, `README.md`. No plugin imports another plugin's source or Core internals. Auto-discovered via `plugin.toml` (no shared registration bottleneck).
7. **Never commit personal data, media, credentials, Playnite binaries/code, or proprietary theme assets.**

## Orchestration & Review Policy
- Follow the global model roster: build, plan, and review ONLY with **Opus**, **Astra**, or **Neon**. Independent reviewer MUST be a different model family from the builder. **Hydrogen** only for scoped visual critique alongside Neon. **Terra/Sonnet** only for read-only scouts.
- Swarming WIP cap: max 4 concurrent disjoint writers (5 for fully independent `/plugins/<slug>/` packages), each in its own worktree. Coordinator owns root manifests, contracts, and serialized integration.
- **Landing queue (`wheelsdown`):** Land ALL parallel worktree branches onto `main` via `wheelsdown land <branch> --json` (never merge or reset `main` by hand; commit on the branch first; use `--check --json` for pre-review evidence).
- Git author/committer: `eve-ai-dev <eve.ai.ahh@gmail.com>`. Never push or create remotes without explicit authorization.

## Release & Auto-Update Cadence
- **Cut both `Estable` and `Desarrollo` releases regularly:** Publish periodic GitHub releases on **Estable** (`vMAJOR.MINOR.PATCH`) and **Desarrollo** (`main-YYYYMMDD-<sha>` prereleases per [docs/contracts/updater-v1.md](docs/contracts/updater-v1.md)) as meaningful batches land on `main` — do not leave either channel stale even with a single user.
- **Keep the real in-app updater working end-to-end:** Even for one user, the full Windows in-app update experience must work reliably: passive non-intrusive check & notification when a newer release exists (*"hay actualización nueva"* — never a modal popup or focus steal), verified SHA-256 download, and atomic restart-apply (`ReplaceFileW` + rollback).
- **Release gate:** Bump `APP_VERSION` in `core/app/main.blood`, verify `PlayCaddy.exe --version`, pass `scripts/win-e2e-smoke.ps1` + `scripts/win-pack-share.ps1`, and publish `PlayCaddy-<tag>-win-x64.zip`, standalone `PlayCaddy.exe`, and `SHA256SUMS.txt` matching `updater-v1.md`.

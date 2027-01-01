# PlayCaddy — current state

**Release `v0.2.0` · 2027-01-01.** The [design brief](docs/change-brief.md) defines the architectural targets and [docs/DESIGN.md](docs/DESIGN.md) owns the UI visual design system. The coordinator integrates branches through `wheelsdown`.

## In this tree

- **Toolchain & Core:** Blood `v0.0.28` with `pkg/ui` pinned to `anomalyco/blood@c3b7430d`, Windows C11 shims, SQLite/FTS5 (`bsqlite`), standalone .NET 8 Playnite importer (`importer/`), Flow/Flux Launcher integrations, and read-only MCP server (`playcaddy-mcp/`).
- **UI, Shortcuts & Onboarding:** Desktop (Details, Grid, Table) with a unified left dock (`Explorador` + `Filtros`), centralized `kit.blood` visual system, optical icon alignment, touching text carets, top-bar Activity bell + zero-CLS progress strip, whole-view `Ctrl+A` & keyboard shortcuts with hold-`Ctrl` cheat sheet and expanded `Ctrl+K` command palette, Hub (`Inicio`, `Estadísticas`, `Resumen del año`, `Qué jugar`, `Por jugar`), instant `F11` Fullscreen, Theme Studio, Settings, and auto-opening first-run onboarding with live local counts, Playnite migration shortcut, and inline DPAPI API key entry.
- **Resilient Search, Scanners & Metadata:** Shared Roman↔Arabic and `&`↔`and` title matching across Desktop, Fullscreen, and Flux; multi-store local installation discovery (Steam, EA, Xbox, Battle.net, Ubisoft, Amazon); editable artwork picker search with clickable near-match suggestions and trusted saved store links; post-game `Ludusavi` save backup prompts and context-menu restore.
- **Verified Windows x64 Benchmarks (`v0.1.0` baseline; measured on 2560×1440 @ 144 Hz test monitor; supports any display refresh rate & VRR; 2,576-game library):**
  - Barebone: `345 ms` startup, `50.7 MiB` Private WS, `0.52%` idle CPU (1 core), `1` process, `379` handles.
  - Real library: `2.41 s` startup, `92.6 MiB` Private WS (below the `120 MiB` cap), `0.52%` idle CPU, `0.93%` interaction CPU (`0.00 MiB` leak), `p50 = 6.92 ms` / `p99 = 7.11 ms` (`--bench 300`).
  - While gaming: `12.5 MiB` Private WS and `0.62%` CPU (`>515 MiB` freed vs Playnite).
- **27 Bundled Plugin Packages:** 23 sandboxed Lua plugins + 4 Trusted Workers (`xbox-library`, `ludusavi`, `sunshine`, `rubylight`), with community marketplace at [`Heeervas/playcaddy-plugins`](https://github.com/Heeervas/playcaddy-plugins).

## Known limitations (v0.2.0)

- Account-only store sign-in (`battlenet-library`, `playstation-library`, `ubisoft-library`) remains opt-in / partial (local installation discovery covers installed games on Battle.net and Ubisoft).
- Trusted Workers (`ludusavi`, `sunshine`, `xbox-library`, `rubylight`) require external binaries/setup and explicit SHA-256-bound user consent.
- Handheld game-pause (`PlayState`-style) and optional lightweight session telemetry are tracked on [docs/ROADMAP.md](docs/ROADMAP.md).

See [validation gates](.agents/validation.md) and [recurring implementation issues](docs/SPOTTED-PATTERNS.md). `tasks/` is gitignored and local-only.

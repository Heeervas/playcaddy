# PlayCaddy — current state

**Release `v0.1.0` · 2026-12-31.** The [design brief](docs/change-brief.md) defines the architectural targets. The coordinator integrates branches through `wheelsdown`.

## In this tree

- **Toolchain & Core:** Blood `v0.0.28` with `pkg/ui` pinned to `anomalyco/blood@c3b7430d`, Windows C11 shims, SQLite/FTS5 (`bsqlite`), standalone .NET 8 Playnite importer (`importer/`), Flow/Flux Launcher integrations, and read-only MCP server (`playcaddy-mcp/`).
- **UI & Onboarding:** Desktop (Details, Grid, Table), Hub (`Inicio`, `Estadísticas`, `Resumen del año`, `Qué jugar`, `Por jugar`), instant `F11` Fullscreen, Theme Studio, Settings, and a built-in 3-step first-run onboarding (stores + Playnite read-only migration shortcut, curated plugin toggles, and free API key setup guide).
- **Verified Windows x64 Benchmarks (measured on 2560×1440 @ 144 Hz test monitor; supports any display refresh rate & VRR; 2,576-game library):**
  - Barebone: `345 ms` startup, `50.7 MiB` Private WS, `0.52%` idle CPU (1 core), `1` process, `379` handles.
  - Real library: `2.41 s` startup, `92.6 MiB` Private WS (below the `120 MiB` cap), `0.52%` idle CPU, `0.93%` interaction CPU (`0.00 MiB` leak), `p50 = 6.92 ms` / `p99 = 7.11 ms` (`--bench 300`).
  - While gaming: `12.5 MiB` Private WS and `0.62%` CPU (`>515 MiB` freed vs Playnite).
- **26 Bundled Plugin Packages:** 23 sandboxed Lua plugins + 3 Trusted Workers (`xbox-library`, `ludusavi`, `sunshine`), mirrored in the public marketplace [`Heeervas/playcaddy-plugins`](https://github.com/Heeervas/playcaddy-plugins).

## Known limitations (v0.1.0)

- Account-only store sign-in (`battlenet-library`, `playstation-library`, `ubisoft-library`) remains opt-in / partial.
- Trusted Workers (`ludusavi`, `sunshine`, `xbox-library`) require external binaries/setup and explicit SHA-256-bound user consent.
- Handheld game-pause (`PlayState`-style) and optional lightweight session telemetry are tracked on [docs/ROADMAP.md](docs/ROADMAP.md).

See [validation gates](.agents/validation.md) and [recurring implementation issues](docs/SPOTTED-PATTERNS.md). `tasks/` is gitignored and local-only.

# PlayCaddy

Standalone, local-first, native GPU-accelerated game library and launcher for Windows (Desktop + Fullscreen), built to replace Playnite with dramatic RAM/startup/responsiveness improvements and zero focus-stealing background jobs.

## Key Design Pillars
- **One native executable (`playcaddy.exe`)** — Blood `v0.0.25` (D3D12 + DirectWrite + DComp Acrylic; Rust fallback if Spike 0 fails) powering both Desktop (`CustomNovaX`-inspired) and Fullscreen (`Aniki ReMake`-inspired) modes.
- **Responsive 2K@144Hz from minute 1** — fluid breakpoints, per-monitor DPI scaling, `p99 ≤ 6.9 ms` frame budget, `≤ 120 MB` idle RAM, `< 1 s` cold start.
- **Zero focus theft** — passive Activity Drawer, no modal plugin dialogs, background work paused during gameplay.
- **Microkernel + 46 independent `/plugins/<slug>/` packages** — out-of-process sandboxed Lua (`playcaddy.exe --plugin-host`) + explicitly trusted external workers over one JSON-RPC 2.0/stdio protocol.
- **Zero media re-download** — one-time read-only Playnite LiteDB + `ExtensionsData` migration reusing existing covers, logos, and trailers via NTFS hardlinks (or `--copy`).
- **Enhanced Flow Launcher integration** — live local IPC + atomic fallback with HLTB, playtime, `!fav`, and `!installed` filters.

See [docs/change-brief.md](docs/change-brief.md) for the complete architecture, 65/65 extension reconciliation, and swarm wave plan, and [STATE.md](STATE.md) for live progress.

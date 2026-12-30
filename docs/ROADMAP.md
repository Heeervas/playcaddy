# PlayCaddy — Roadmap

High-level product milestones beyond the current active wave. Operational state lives in [STATE.md](../STATE.md); technical architecture and contracts live in [docs/change-brief.md](change-brief.md).

## Current Polish & v1 Acceptance
- **La Poda complete:** Playnite media reconciliation and structured list import are native. The 26 packages comprise 13 stores, 2 public sources and 11 optional plugins.
- **144 Hz Fluidity & Speed (Feature #1):** Paint-only `fast_hover` across Homepage, Grid, Details, Editor, and Fullscreen; zero UI-thread I/O; verified `p99 ≤ 6.9 ms` on Windows 2560×1440 @ 144 Hz (`PR-16A`).
- **Windows Reliability & E2E Smoke:** WAL-safe metadata refresh (`PR-16B`), bundled Microsoft-signed `WebView2Loader.dll`, mandatory Windows E2E smoke gate before every release swap.
- **Brand Identity & 4 Live Styles:** Angular P vector mark, multi-resolution transparent `.ico` (16–256 px), live taskbar/window icon switching, and 4 colour styles (**Play de cristal** default, **Borde rojo**, **Play incandescente**, **Menta**) (`feat/brand-styles`).
- **Smart "Qué jugar" (PlayNext + Descartar + Duelo 1v1):** 100% local deterministic Blood engine (`< 2.5 ms` over 3,500+ games) grounded in decision & gaming psychology (`PR-17A/B`).
- **Store Auth & Launcher Bypass:** 1-click ephemeral WebView2 store logins, silent Steam `-silent -applaunch`, direct GOG/sub-launcher bypass, and multi-action split **`▶ INICIAR │ ▾`** (`PR-7C/D`, `PR-14`, `PR-15`).

## Post-v1 Launch & Showcase
- **PlayCaddy Showcase Video (Blood-inspired replacement film):**
  - Produce a crisp, high-impact launch/showcase video inspired by the **Blood** language & native-replacement showcase videos (such as the Spotify replacement demos): contrasting legacy bloated WPF/Electron/Chromium launchers against PlayCaddy's native **~13 MB Blood binary**, **~105 MB RAM**, **< 1 ms median frame pacing @ 144 Hz**, **1.6 ms local recommendation engine**, **26 plugins (23 sandboxed Lua and 3 trusted workers)**, **zero focus theft**, and **35 ms Flux Launcher integration**.
  - Execute only once all v1 features, brand styles, and Windows 144 Hz E2E acceptance are verified green end-to-end.

# PlayCaddy — Roadmap

High-level product milestones beyond the current active wave. Operational state lives in [STATE.md](../STATE.md); technical architecture and contracts live in [docs/change-brief.md](change-brief.md).

## Current Polish & v1 Acceptance
- **La Poda complete:** Playnite media reconciliation and structured list import are native. The 26 packages comprise 13 stores, 2 public sources and 11 optional plugins.
- **144 Hz Fluidity & Speed (Feature #1):** Paint-only `fast_hover` across Homepage, Grid, Details, Editor, and Fullscreen; zero UI-thread I/O; verified `p99 ≤ 6.9 ms` on Windows 2560×1440 @ 144 Hz (`PR-16A`).
- **Windows Reliability & E2E Smoke:** WAL-safe metadata refresh (`PR-16B`), bundled Microsoft-signed `WebView2Loader.dll`, mandatory Windows E2E smoke gate before every release swap.
- **Brand Identity & 4 Live Styles:** Angular P vector mark, multi-resolution transparent `.ico` (16–256 px), live taskbar/window icon switching, and 4 colour styles (**Play de cristal** default, **Borde rojo**, **Play incandescente**, **Menta**) (`feat/brand-styles`).
- **Smart "Qué jugar" (PlayNext + Descartar + Duelo 1v1):** 100% local deterministic Blood engine (`< 2.5 ms` over 3,500+ games) grounded in decision & gaming psychology (`PR-17A/B`).
- **Store Auth & Launcher Bypass:** 1-click ephemeral WebView2 store logins, silent Steam `-silent -applaunch`, direct GOG/sub-launcher bypass, and multi-action split **`▶ INICIAR │ ▾`** (`PR-7C/D`, `PR-14`, `PR-15`).

## Approved Waves · P0–P5

- **P0 · Refresh CPU & missing media:** Poll active plugins every 2 ms, back off to 15 ms while waiting and wake immediately for UI work. Remember HTTP 404/410 for 24 hours per game, role and exact URL; a forced refresh can retry sooner.
- **P1 · Details & trailers:** Scroll the full hero with the dossier, then dock the 86 px play bar without moving the page. Add **YouTube Walkthrough** under **Guías y Wiki**. If store trailers and linked videos fail, Steam Trailers can search by title with an editable suffix (default: `gameplay showcase no commentary`).
- **P2 · Logros con Alma:** Give achievements their own richer view in the game dossier.
- **P3 · Scrollable Inicio:** Browse up to 100 games per rail. Reorder games in **Por jugar** or remove them from the queue without deleting them from the library.
- **P4 · Estadísticas & Resumen del Año v2** (priority P2): Explore play history in the redesigned statistics and annual recap views.
- **P5 · «Qué jugar» v2** (priority P2): Browse a 100-game rail, rotate suggestions or choose **Menos como este**. Adaptive Tinder mode prepares the next two games while you decide.

## Planned & Exploratory Backlog
- **Core Game Pause & AFK Playtime (`PlayState`-inspired, Handheld & Moonlight-first):** Native opt-in game pause/suspend designed around handheld PCs and Moonlight/Sunshine streaming sessions — pauses/mutes verified single-player game processes from a controller chord or Quick Menu, subtracts paused/AFK time from session playtime, and strictly blocks suspension on anti-cheat-protected titles (EAC, BattlEye, etc.). Requires a dedicated design pass before implementation.
- **Optional Lightweight Session Telemetry (FPS / CPU / GPU):** Opt-in per-session hardware metrics (e.g. avg/1%-low FPS, CPU/GPU/RAM peaks) with strict budget guardrails so monitoring never wakes idle processes or degrades in-game performance.
- **Blood Toolchain & `pkg/ui` Upgrade (`v0.0.25` → `v0.0.28+`):** Tracked workspace migration to adopt upstream `pkg/ui` improvements (non-stalling D3D12 texture uploads, 1024 uploaded image slots, DirectWrite ClearType, smooth discrete wheel scrolling, and DirectComposition alpha fixes) after reconciling compiler visibility/ownership changes.

## Post-v1 Launch & Showcase
- **PlayCaddy Showcase Video (Blood-inspired replacement film):**
  - Produce a crisp, high-impact launch/showcase video inspired by the **Blood** language & native-replacement showcase videos (such as the Spotify replacement demos): contrasting legacy bloated WPF/Electron/Chromium launchers against PlayCaddy's native **~13 MB Blood binary**, **~105 MB RAM**, **< 1 ms median frame pacing @ 144 Hz**, **1.6 ms local recommendation engine**, **26 plugins (23 sandboxed Lua and 3 trusted workers)**, **zero focus theft**, and **35 ms Flux Launcher integration**.
  - Execute only once all v1 features, brand styles, and Windows 144 Hz E2E acceptance are verified green end-to-end.

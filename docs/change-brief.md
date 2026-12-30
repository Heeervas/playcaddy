# PlayCaddy — design brief

**Classification:** `risk high · size T3 (M+) · novelty P2/P3` · **Profile:** `product`
**Scope:** Original design targets and estimates, not a feature checklist. See [current status](../STATE.md) for implementation gaps.
**Primary Stack:** Blood `v0.0.25` (`x86_64-pc-windows-msvc`) · **Fallback:** Rust (identical architecture & portable contracts)
**Target:** Windows x64, 2560×1440 @ 144 Hz reference viewport.
**Design provenance:** Playnite compatibility research and architecture review (2026-12-27).

---

## 1. Outcome, Scope & Exclusions

Build **PlayCaddy**, a standalone, local-first Windows game launcher and library manager. Support migration from Playnite, reduce idle memory use and keep the interface responsive during background work.

### Inclusions
- **One native GPU-accelerated executable (`playcaddy.exe`)** serving both **Desktop** (`CustomNovaX`-inspired) and **Fullscreen** (`Aniki ReMake`-inspired) modes over ONE shared renderer, ONE database (`bsqlite`/SQLite), and ONE state store.
- **Responsive & DPI-aware from minute 1**: Primary acceptance at **2560×1440 @ 144 Hz** (`p99 ≤ 6.9 ms`), fluidly adapting from 720p / 1280×800 (Steam Deck) / 1080p / 1440p / ultrawide to 4K and 100%–200% Windows DPI scaling.
- **Standalone migration without re-downloading media**: The offline importer reads a snapshot of Playnite’s 17 LiteDB databases and deep-copies `ExtensionsData`. Reuse `library\files` and `ExtraMetadata` via same-volume NTFS hardlinks with copy-on-replace discipline, or `--mode copy`.
- **Extension coverage targets**:
  - **4** absorbed into Core, **11** absorbed into the declarative Theme Engine, **46** originally planned as self-contained mini-packages under `/plugins/<slug>/` (`42` sandboxed out-of-process Lua + `4` explicitly trusted external JSON-RPC workers).
  - Includes **all 8 store libraries** (Steam, Epic, GOG, EA App, Battle.net, PlayStation, Ubisoft Connect, Xbox), **all 9 metadata providers**, emulator/folder scanners, achievements, HLTB, reviews, microtrailers, Sunshine, and Ludusavi.
- **Enhanced Flow Launcher plugin (mandatory)**: Live local IPC + atomic fallback index supporting fuzzy search, `!fav`, `!installed`, playtime, HLTB duration badges, and launch/details/fullscreen/favorite actions.
- **Browser-first Auth**: System default browser + `playcaddy://auth/<provider>` deep-link callback FIRST; on-demand Windows WebView2 popup ONLY for stores requiring embedded web auth (destroyed immediately after login, `0` idle processes).
- **Zero focus theft by construction**: Instant cold startup from cached snapshot (`<1 s`), passive Activity Drawer, NO modal dialog API for plugins, background enrichment paused during gameplay, headless/Job-Object worker containment.

### Exclusions (Preserved Boundaries)
- Skip disabled extensions and directories without a valid manifest.
- **No bidirectional Playnite sync** (independent app; Playnite stays untouched as read-only backup).
- **No WPF/XAML runtime compatibility** (clean-room declarative Theme Engine instead).
- **No permanent Chromium/CEF runtime** and **no unaudited Blood `pkg/tls`** (WinHTTP/Schannel + Windows DPAPI only).
- **No in-process third-party DLL plugins** and **no Playnite source code or proprietary assets copied** (clean-room OSS-ready implementation).

---

## 2. Reuse & External Prior Art (M+ Discovery Floor)

| Source (Accessed 2026-12-27) | Decision | Concrete Takeaway / Trade-off |
|---|---|---|
| **Playnite snapshot and LiteDB** | **Adapt** | Reuse existing covers, icons, backgrounds, logos and trailers. Read the snapshot with a compatible LiteDB version in a separate C# importer instead of writing a LiteDB parser in Blood. |
| **Blood (`anomalyco/blood` v0.0.25)** — [github.com/anomalyco/blood](https://github.com/anomalyco/blood) | **Adopt (Spike-gated)** | Native `x86_64-pc-windows-msvc` binary, active `pkg/ui/win` (Direct3D 12 + DirectWrite + DComp Acrylic shipped 2026-12-27), `pkg/bsqlite`, `pkg/lua`, `pkg/image`, `pkg/audio`, `pkg/fuzzy`, `pkg/motion`, plus official `skills/blood`. Pre-alpha `0.x` risk mitigated by pinned version + Spike 0 + portable contracts. |
| **FTLC (`rysana-os/ftlc` v0.4.27)** — [github.com/rysana-os/ftlc](https://github.com/rysana-os/ftlc) | **Reject** | Windows target (`docs/targets/x64-windows.md`) exposes POSIX only, no `<windows.h>`, no `_WIN32`, no DLLs (`dlopen` returns null), no prebuilt system library linking. Cannot host native Win32/D3D12/XInput/Media Foundation UI. |
| **Playnite (`JosefNemec/Playnite`)** — [github.com/JosefNemec/Playnite](https://github.com/JosefNemec/Playnite) | **Adapt concepts** | Adopt dual Desktop/Fullscreen UX, rich library taxonomy, and filter presets; reject WPF/CEF bloat, modal progress dialogs, and in-process C# plugin crash domains. |
| **Pegasus Frontend (`mmatyas/pegasus-frontend`)** — [github.com/mmatyas/pegasus-frontend](https://github.com/mmatyas/pegasus-frontend) | **Adapt concepts** | Adopt decoupled declarative theme presentation; avoid heavy QML scripting runtime by using pure TOML tokens + layout slots + live visual editor. |
| **Heroic Games Launcher** — [github.com/Heroic-Games-Launcher/HeroicGamesLauncher](https://github.com/Heroic-Games-Launcher/HeroicGamesLauncher) | **Adapt pattern** | Adopt isolated out-of-process worker pattern for tricky storefront APIs/tools; reject Electron/Chromium memory footprint. |

---

## 3. Architecture & Frozen Contracts

```text
                    playcaddy.exe (Blood v0.0.25 · D3D12 + DComp)
 ┌─────────────────────────────────────────────────────────────────┐
 │   CustomNovaX Desktop Theme       Aniki ReMake Fullscreen Theme │
 │               Shared Responsive Native GPU Renderer             │
 ├─────────────────────────────────────────────────────────────────┤
 │ Library · FTS5 Search · Launch · Sessions · Scanners · Media    │
 │ Playlists · Duplicates · Durable Jobs · Passive Activity Drawer │
 ├──────────────────────────┬──────────────────────────────────────┤
 │ SQLite / bsqlite (1 writer) │ Host Capability Broker            │
 │ Owned Media + LOD Cache     │ WinHTTP · DPAPI · FS · Auth · Run │
 └──────────────────────────┴───────────────────┬──────────────────┘
                                                │ JSON-RPC 2.0 / stdio (v1)
                                  ┌─────────────┴──────────────┐
                                  │ Sandboxed Lua Hosts (23)   │ (playcaddy.exe --plugin-host,
                                  │ Trusted Ext Workers (3)    │  spawned on demand, 0 idle)
                                  └────────────────────────────┘
  Playnite Snapshot ──(one-time C# importer)──► PlayCaddy
  Flow Launcher     ◄───(local IPC + fallback)──► PlayCaddy
```

### Key Architectural Contracts (Frozen After W3 Five-Pilot Dogfood)
1. **Plugin Protocol v1 (`docs/contracts/plugin-v1.md`)**:
   - **One wire protocol (JSON-RPC 2.0 over stdio), two trust classes**:
     - `lua` (23 plugins): sandboxed `pkg/lua` running **out-of-process** via `playcaddy.exe --plugin-host` (spawned on demand, terminated when idle → `0` idle processes). No raw `io`/`os`/FFI/sockets; host broker enforces every declared capability (`games.read/propose`, `hltb.write`, `achievements.write`, `media.import`, `net:https:<host>`, `fs.read/write:<scope>`, `auth:<provider>`, `run:<tool>`, `ui.contribute`).
     - `trusted-worker` (3 plugins: `ludusavi`, `sunshine`, `xbox-library`): external executables over the same JSON-RPC protocol, explicitly labeled **"full access / trusted"** (Job Objects provide resource/cleanup containment, never mislabeled as a security sandbox).
   - **Declarative UI only**: Plugins contribute typed data & action IDs into named slots (`details.<section>`, `home.sections`, `sidebar.items`, `game.badges`, `game.context_actions`, `fullscreen.home`, `fullscreen.game`, `settings.<plugin>`). **No modal dialogs, no plugin windows, no HTML injection, no private APIs for first-party plugins.**
2. **Theme Spec v1 (`docs/contracts/theme-v1.md`)**:
   - Declarative `theme.toml` + assets (no XAML): tokens (colors, blur/Acrylic, radii, fonts, spacing), logical-pixel responsive breakpoints (`<900`, `900–1439`, `1440–2099`, `≥2100`), fluid units (`rem`, `clamp()`, ratios), ordered detail sections (exact 15-slot CustomNovaX order), audio/SFX/OST hooks (Aniki ReMake), and separate user-override layer edited live in-app with undo/reset/duplicate/export.
3. **Core Schema (`core/db/migrations/`)**:
   - Single-writer SQLite/bsqlite (`games` preserving Playnite `legacy_guid`, `game_sources`, `game_actions`, `game_fts`, `terms`/`game_terms`, `collections`/`collection_items`, `media`, `sessions`, `playtime_adjustments`, `achievements`, `hltb`, `duplicate_groups`/`duplicate_members`, durable `jobs`, `plugin_kv`, `import_runs`/`import_items`, `settings`). Secrets stored strictly in Windows DPAPI, never SQLite.
4. **Media & Hardlink Safety (`docs/contracts/import-v1.md`)**:
   - Hardlink **immutable** media only (`library\files`, `ExtraMetadata`); any future media replacement writes a new file + atomic rename (never mutates linked bytes in-place). Always deep-copy mutable `ExtensionsData`. Offer `--mode copy` flag for cross-volume or fully duplicated bytes.

---

## 4. Extension capability mapping

The original wave plan below is historical. The current bundle has **26 packages** (23 Lua, 3 trusted workers). See [archived packages](../archived-plugins/) for retirements. Core now writes optional OBS text, F3 tidies links, and the Hub breaks down the selected year. The Dossier finds related games and company credits from local facets; image refresh can target games missing artwork. Mi partida reads acquisition, moods and ordered lists directly; library settings unify duplicate terms and review repeated games. Core groups copies and the Dossier manages the primary. La Poda ends with native Playnite media reconciliation and structured list import, leaving 13 stores, 2 public sources and 11 optional plugins.

The design assigns features to Core, the theme engine or independent packages. This is a scope map, not a guarantee of working store authentication or complete feature parity.

| Destination | Count | Mapped Playnite Extensions |
|---|---:|---|
| **Core** | 4 | `GameActivity` (`sessions/history`), `FriendlySetTime` (`sessions/adjustments`), `Playlist` (`library/playlists`), `LogOpen` (`diagnostics/logs`) *(plus native Emulator & Folder Scanners)* |
| **Theme Engine** | 11 | `ThemeModifier`, `ThemeOptions`, `ThemeExtras`, `DKGThemeModifier`, `CustomFadeAnim`, `ThemesDetailsViewToGridViewConverter`, `StartPage`, `AnikiHelper` (presentation), `ExtraMetadataFullscreenModeHelper`, `SuccessStoryFullscreenHelper`, `ScreenSaver` |
| **Lua Plugins (`/plugins/<slug>`) — W3 Pilots** | 5 | `steam-library`, `steamgriddb`, `hltb`, `duplicate-hider`, `flow-exporter` *(+ `flow-launcher-plugin/`)* |
| **Lua Plugins — W4** | 13 | `epic-library`, `gog-library`, `ea-library`, `gog-metadata`, `igdb-metadata`, `pcgamingwiki-metadata`, `steam-metadata`, `extra-metadata`, `media-tools`, `simple-game-import`, `steam-trailers`, `success-story`, `steam-reviews` |
| **Lua Plugins — W5** | 11 | `battlenet-library`, `playstation-library`, `ubisoft-library`, `launchbox-metadata`, `mobygames-metadata`, `rawg-metadata`, `screenscraper-metadata`, `duplicate-finder`, `game-relations`, `metadata-utilities`, `check-dlc` |
| **Lua Plugins — W6** | 13 | `lootlog`, `company-companion`, `gamepass-catalog`, `mindgame`, `library-exporter`, `link-utilities`, `listicles`, `nexus-mods`, `now-playing`, `gg-deals`, `play-next`, `year-in-review`, `twitch-links` |
| **Trusted Workers (`/plugins/<slug>`)** | 4 | `play-state` (W5), `xbox-library` (W5), `ludusavi` (W6), `sunshine` (W6) |

---

## 5. Repository layout

See the [contribution guide](../CONTRIBUTING.md) for the public development workflow.

```text
playcaddy/
├── AGENTS.md, README.md, STATE.md, CONTRIBUTING.md, SECURITY.md, LICENSE
├── core/                  # app, db/migrations, library, launch, sessions, scanners, media, jobs, auth, plugins, ipc, diagnostics
├── ui/                    # renderer, theme-engine, navigation, components, desktop, fullscreen, activity-drawer, locales/{es_ES,en_US}
├── themes/                # customnovax/, aniki-remake/ (theme.toml + clean assets)
├── core/winhost/shims/    # Thin C ABI shims: media-foundation, controller (XInput), webview2, platform (WinHTTP/DPAPI/JobObjects)
├── importer/              # Disposable C#/.NET CLI using Playnite's LiteDB version + reconciliation report
├── plugins/<slug>/        # 26 independent mini-packages (each: plugin.toml, src/, tests/, README.md, LICENSE)
├── flow-launcher-plugin/  # Upgraded Flow Launcher C# plugin (live IPC + atomic fallback, HLTB, !fav, !installed)
├── tests/                 # contracts, integration, migration, performance, fixtures
├── docs/                  # Design brief, patterns and contracts/{plugin,theme,import,flow}-v1.md
└── scripts/               # Local validation and optional remote Windows build tools
```

---

## 6. Swarming Waves & Exact Model Per Phase

See [AGENTS.md](../AGENTS.md) for project review, ownership and integration rules.

| Phase / Wave | Goal & Parallel Tracks (Disjoint Ownership) | Coordinator | Builders (Disjoint Worktrees) | Independent Reviewer (Cross-Family) | Scouts / UI Critique |
|---|---|---|---|---|---|
| **W0 · Spike 0** *(Gate — Stop on 1st failure)* | **Gate A**: Blood `v0.0.25` + Clang/WinSDK on the Windows build host, `pkg/ui` large cover grid + blur + DPI + `bsqlite` + RAM/FPS. **Gate B**: Media Foundation microtrailer + XInput + audio mute + Lua host isolation + WinHTTP + deep-link/WebView2. **Gate C** *(parallel)*: C# `LiteDB.dll` read-only snapshot export & reconciliation. | **Neon High** | **A/D**: Neon High (UI and runtime spikes) · **B/C**: Opus High (`core/winhost/shims/`, `importer/`) | **Astra XHigh** (reviews Opus & Neon spikes + gate receipts) | **Terra High** (read-only API/SDK scout) |
| **W1 · Core & Contracts** | 4 parallel tracks: `db+library+launch+sessions` · `importer+media/LOD` · `renderer+theme-engine+navigation` · `jobs+auth+plugins+ipc`. | **Neon High** | **2× Opus High** + **1× Astra High** *(bounded slice <80 turns)* + **1× Neon High** | **Cross-family**: Astra XHigh reviews Opus/Neon; Opus High reviews Astra | **Terra High** |
| **W2 · Usable Desktop (`CustomNovaX`)** | 4 parallel tracks: `ui/desktop` + `CustomNovaX` theme · migration + hardlink media reconciliation · scanners/playlists/diagnostics · Activity Drawer + settings + live theme customizer + `es_ES`. **First usable daily-driver release.** | **Neon High** | **2× Opus High** + **2× Neon High** | **Astra XHigh** (full integrated W2 candidate review) | **Neon High + 2× Hydrogen High** (visual/UX critique of `CustomNovaX` & Settings) |
| **W3 · 5 Pilot Plugins + Fullscreen (`Aniki ReMake`) + Flow** | 4 parallel tracks: `steam-library` + `steamgriddb` · `hltb` + `duplicate-hider` · `flow-exporter` + `flow-launcher-plugin` · `ui/fullscreen` + `Aniki ReMake` theme + microtrailers/SFX. **Dogfoods public API → Freezes Contract v1.** | **Neon High** | **2× Opus High** + **1× Astra High** *(contract/pilot slice)* + **1× Neon High** | **Cross-family**: Astra XHigh reviews Opus/Neon; Opus High reviews Astra | **Neon High + 2× Hydrogen High** (Fullscreen Aniki & responsive critique) |
| **W4 · Swarm Batch 1 (13 Plugins + Ach. Fullscreen)** | 4 parallel disjoint `/plugins/` tracks: **A** (`epic`, `gog`, `ea`) · **B** (`gog-meta`, `igdb`, `pcgamingwiki`, `steam-meta`) · **C** (`extra-meta`, `media-tools`, `simple-import`, `steam-trailers`) · **D** (`success-story`, `steam-reviews` + fullscreen ach. slot). | **Neon High** | **2× Opus High** + **1× Astra High** + **1× Neon High** | **Cross-family** (Opus ↔ Astra / Neon per batch) | **Terra High / Sonnet** (read-only store API docs scouts) |
| **W5 · Swarm Batch 2 (13 Plugins: Remaining Stores & Meta)** | 4 parallel tracks: **A** (`battlenet`, `playstation`, `ubisoft`) · **B** (`play-state`, `xbox` trusted workers) · **C** (`launchbox`, `mobygames`, `rawg`, `screenscraper`) · **D** (`duplicate-finder`, `game-relations`, `metadata-utilities`, `check-dlc`). | **Neon High** | **2× Opus High** + **1× Astra High** + **1× Neon High** | **Cross-family** (Opus ↔ Astra / Neon per batch) | **Terra High / Sonnet** (store auth/API scouts) |
| **W6 · Swarm Batch 3 (15 Companion & Discovery Plugins)** | 4 parallel tracks: **A** (`ludusavi`, `now-playing`, `sunshine`) · **B** (`lootlog`, `mindgame`, `listicles`, `play-next`, `year-in-review`) · **C** (`gamepass-catalog`, `nexus-mods`, `gg-deals`) · **D** (`company-companion`, `library-exporter`, `link-utilities`, `twitch-links`). | **Neon High** | **2× Opus High** + **1× Astra High** + **1× Neon High** | **Cross-family** (Opus ↔ Astra / Neon per batch) | **Terra High / Sonnet** |
| **W7 · Integrated Hardening & Acceptance** | Real-library regression suite on the Windows build host: 30-min trailer-download focus-theft test, 2K@144Hz profiling, DPI/resolution matrix, crash/hang plugin chaos tests, final reconciliation. | **Neon High** | **2× Opus High** + **2× Neon High** *(fixes routed to owning package)* | **Astra XHigh** (adversarial final gate review) | **Neon High + 2× Hydrogen High** (final micro-polish visual pass) |

---

## 7. Estimated Physical LOC, Effort & Time

*LOC estimates measure review and maintenance surface (never a target or quota). Greenfield build: `-0` existing repo lines removed (spike scaffolding retired after W0). Dependency lockfiles excluded.*

| Scope / Wave | +Production LOC | +Tests LOC | +Docs / Config | Notes |
|---|---:|---:|---:|---|
| **W0 — Spike 0** | 3–6k | 1.5–3k | 0.5–1k | Disposable spike (local-only) + kept `core/winhost/shims/` & `importer/` seed |
| **W1 — Foundations** | 12–22k | 6–12k | 1.5–3k | Core DB, media/LOD, jobs, broker, Lua host, renderer/theme engine |
| **W2 — Desktop + Migration** | 10–20k | 5–11k | 1.5–3k | Usable Desktop (`CustomNovaX`), live theme editor, full migration |
| **W3 — Pilots + Fullscreen + Flow** | 10–20k | 5–10k | 1.5–3k | `Aniki ReMake`, 5 pilot plugins, enhanced Flow Launcher, Contract v1 freeze |
| *Subtotal (Usable Dual-Mode Product + 5 Pilots)* | ***35–68k*** | ***17.5–36k*** | ***5–10k*** | *Already replaces Playnite daily use for browsing, launching, Steam, HLTB, Flow* |
| **W4 — Batch 1 (13 plugins)** | 9–20k | 5–12k | 1.5–3k | Epic/GOG/EA + 4 metadata + media/trailers + achievements/reviews |
| **W5 — Batch 2 (13 plugins)** | 10–22k | 5–13k | 1.5–3k | Battle.net/PSN/Ubisoft/Xbox + PlayState + 4 metadata + utilities |
| **W6 — Batch 3 (15 plugins)** | 6–15k | 4–9k | 1.5–3k | Ludusavi/Sunshine + discovery/recap/list/export Lua plugins (lean ~200–500 LOC each) |
| **W7 — Integrated Hardening** | 2–4k | 4–7k | 1–2k | Perf harness, chaos tests, migration reconciliation, docs closeout |
| **Full-Target Total (61/61 capabilities)** | **62–129k** | **35.5–77k** | **10.5–20k** | *Astra upper bound was 89–173k prod; pruned here by sharing thin Lua SDK conventions across 42 small plugins.* |

### Effort, Complexity & Time
- **Complexity:** **Large / High** — driven by (1) pre-alpha Blood `0.x` Windows GPU/FFI integration, (2) 8 heterogeneous storefront auth/API surfaces, (3) 2K@144Hz GPU + MP4 video frame pacing under ≤120 MB RAM, and (4) lossless LiteDB + ExtensionData migration.
- **Rough elapsed agent-swarm time (low confidence — assumes active Windows SSH/build access & user store logins available when needed):**
  - **Spike 0 (W0):** ~1–3 focused sessions (external wait: installing LLVM/WinSDK/Blood on the Windows build host).
  - **Usable Desktop + Migration (W0–W2):** ~1–2 weeks of swarm sessions.
  - **Fullscreen + 5 Pilots + Flow (through W3):** ~2–3 weeks cumulative.
  - **Full 61-capability parity + W7 hardening:** ~5–10 weeks cumulative (largest external unknown: storefront auth changes/rate limits on EA, PSN, Ubisoft, Epic, Xbox).

---

## 8. Dependencies, Operations & Separate Authorization Gates

The design does not authorize installs, repository publication, remote access or use of private data. Obtain separate permission for:
1. **Windows host toolchain installs**: LLVM/Clang 16+ (with `lld-link.exe`), Windows 10/11 SDK (matching VS Build Tools), Blood `v0.0.25` (`blood-0.0.25-windows-x86_64.zip`), and .NET SDK (only if needed to compile the disposable C# LiteDB importer; PowerShell 5.1 probe tested first).
2. **Linux host tooling (optional but recommended for fast `blood check`/`blood test` loops)**: Blood `v0.0.25` Linux archive + `clang`, plus saving the official `blood` skill into the project (and optionally `~/.agents/skills/blood`).
3. **Repository operations**: remote creation, push and publication.
4. **Windows read-only snapshot**: Copying `library\*.db` (with Playnite closed briefly) into a local staging folder for Gate C verification — **zero writes to Playnite's folder**.

---

## 9. Verification Gates, Risks & Blood → Rust Fallback Boundary

### Non-Negotiable Release Gates (Windows, Migrated Library)
1. **2K@144Hz Frame Budget:** `p99 ≤ 6.9 ms` app frame work during sustained scrolling, transitions, and microtrailer playback (missed presents & worst frames reported explicitly).
2. **Idle Memory:** `≤ 120 MB` private working set (80 MB stretch) across the entire PlayCaddy process tree **after** full-library scrolling and returning idle (GPU VRAM reported separately).
3. **Cold Startup:** `< 1.0 s` cold launch to genuinely interactive, populated library.
4. **Zero Focus Theft:** `0` unsolicited foreground transitions during a **30-minute sustained trailer-download + sync backlog** while another app is in foreground, with instant cancellation.
5. **Zero Idle Browser:** `0` WebView2 processes remaining after store auth finishes or cancels.
6. **Lossless Migration:** `0` unexplained missing games, GUIDs, playtime totals, or media pointers; idempotent reruns produce `0` duplicates.
7. **Plugin Chaos Resilience:** Deliberate plugin crash, infinite loop, malformed JSON-RPC, and undeclared capability request leave UI responsive and error surfaced passively.

### Blood → Rust Fallback Boundary (Zero Wasted Architecture)
If **Gate A or B of Spike 0** hits an unrecoverable Blood `0.x` compiler/renderer blocker, we archive the failing reproducer and switch ONLY the compiled host (`core/`, `ui/` renderer integration, Blood bindings) to **Rust** (`rusqlite`, Lua host, `windows-rs`, native GPU/D3D12/`wgpu`), reusing **100% unchanged**:
- SQLite schema & migrations, C# LiteDB importer & Import v1 format,
- Plugin Protocol v1 (JSON-RPC/stdio), `plugin.toml` manifests, all Lua plugin code & external workers,
- Theme Spec v1 (`theme.toml`, tokens, overrides, `CustomNovaX` & `Aniki ReMake` definitions),
- Windows C ABI shims (`media-foundation`, `controller`, `webview2`, `platform`),
- Flow Launcher plugin & black-box contract/performance test suites.

---

## 10. Simpler Alternative & Recommendation

- **Simpler Alternative:** Build only **W0–W3** (Core + Desktop `CustomNovaX` + Fullscreen `Aniki ReMake` + Migration + Enhanced Flow Launcher + 5 pilot plugins) and pause before swarming the remaining 41 plugins. *Sacrifices:* automated sync for the other 7 stores and secondary metadata/companion plugins (imported games still launch fine).
- **Original recommendation:** Validate the toolchain and migration in Wave 0 before building the rest. Retain the portable contracts if a compiler blocker forces a fallback.

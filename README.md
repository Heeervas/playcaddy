# PlayCaddy

**Fast, lightweight, local-first native Windows game launcher — an open-source Playnite & GOG Galaxy alternative without Electron or permanent Chromium.**

[![Release v0.2.0](https://img.shields.io/badge/release-v0.2.0-crimson)](https://github.com/Heeervas/playcaddy/releases/tag/v0.2.0)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Platform: Windows x64](https://img.shields.io/badge/platform-Windows%20x64-lightgrey)]()
[![Plugins Marketplace](https://img.shields.io/badge/plugins-playcaddy--plugins-emerald)](https://github.com/Heeervas/playcaddy-plugins)

[Benchmarks](#verified-benchmarks-playcaddy-vs-playnite) · [Install (Humans)](#easy-install--humans-30-seconds) · [Install (AI Agents)](#easy-install--ai-agents-claude-code-codex-antigravity-pi-openclaw) · [Migrate from Playnite](#migrating-from-playnite-100-read-only) · [API Keys](docs/API-KEYS.md) · [Plugins Marketplace](https://github.com/Heeervas/playcaddy-plugins) · [Write a Plugin](docs/PLUGIN-AUTHORING.md) · [FAQ](#faq)

Unify **Steam, Epic Games, GOG, Xbox / PC Game Pass, EA App, Amazon Games, Battle.net, Ubisoft Connect, itch.io, Riot, Rockstar, Meta Quest/Oculus, and emulated/local games** in one native **DirectX 12** desktop & instant `F11` Fullscreen interface backed by a single local **SQLite** database, declarative TOML themes, and **27 sandboxed out-of-process plugins**.

Runs natively at **any monitor refresh rate** (60 Hz, 120 Hz, 144 Hz, 165 Hz, 240 Hz+, and VRR/FreeSync/G-Sync) with sub-2 ms CPU frame times, **~93 MiB RAM** on a 2,500+ game library, and **~12.5 MiB RAM** while you play.

---

## Why PlayCaddy?

- **Truly lightweight native PC game launcher:** Single `18.7 MiB` x64 binary (`9.3 MiB` portable zip), **1 OS process**, **0 permanent Chromium / CEF / Electron processes**.
- **Desktop + Instant `F11` Fullscreen (Big Picture / HTPC / Handheld):** Switches between Desktop and controller-ready 10-foot Fullscreen in **33 ms** on the same DirectX 12 renderer — no separate app launch, no library reload.
- **Game-time sleep (`12.5 MiB` RAM while gaming):** Frees **>515 MiB of RAM** compared to Playnite the moment you launch a game, while tracking playtime, auto-marking games as Played, and silently refreshing Steam achievements after you exit.
- **Zero focus theft & sandboxed Lua plugins:** Plugins run out-of-process over JSON-RPC 2.0 with minimal declared capabilities and **no modal dialog API** — nothing can pop up over your game.
- **100% local-first, offline-capable & private:** One portable SQLite/FTS5 database, native Windows WinHTTP + DPAPI credential sealing, no mandatory account, no telemetry.
- **Safe read-only Playnite migration:** Import your existing Playnite library, playtime, tags, media, and saved plugin keys without modifying a single Playnite file.
- **Built-in AI agent & MCP support:** Deterministic CLI flags, deep links, and a standalone read-only [MCP server (`PlayCaddy.Mcp`)](playcaddy-mcp/README.md) for Claude Desktop, Codex, Antigravity, and Pi.

---

## Verified Benchmarks (PlayCaddy vs Playnite)

Measured on Windows 11 (`2560×1440` on a `144 Hz` test monitor, RX 9070 XT stock driver profile, 12-thread CPU) using a real **2,576-game library (3,425 total)** and a clean **0-game barebone** profile. Memory is reported as **Private Working Set**; CPU % is reported as `% of 1 logical core` (with total 12-thread CPU % in parentheses).

### Real Library (2,576 visible / 3,425 total games)

| Metric | PlayCaddy `v0.1.0` | Playnite (`--nolibupdate`) | Improvement |
|---|---:|---:|---|
| **Desktop ↔ Fullscreen (`F11` switch)** | **33 ms** (`0.033 s`, 1 proc) | 19,972 ms (`19.97 s`, 8 procs) | **605× faster** |
| **RAM while playing a game** | **12.5 MiB** (`0.62%` CPU) | 527–552 MiB (`10–23%` CPU) | **42× less (>515 MiB freed!)** |
| **Desktop RAM (Private WS)** | **92.6 MiB** | 537.4 MiB | **5.8× less (-82.8%)** |
| **Total Working Set** | **133.8 MiB** | 860.5 MiB | **6.4× less (-84.5%)** |
| **Cold startup → visible window** | **2.41 s** | 8.74 s | **3.6× faster** |
| **Metadata download (5 providers)** | **1.42 s/game** (`42.3/min`, peak `163/min`, non-blocking) | 8.64 s/game median (`19.8 s` mean, modal-blocking) | **6.1× faster (zero UI lock)** |
| **Foreground Idle CPU** | **0.52%** (`0.04%` total) | 13.80% (`1.15%` total) | **26.5× less CPU** |
| **Interaction CPU (scroll + `F11`)** | **0.93%** (`+0.00 MiB` peak) | 6.61% | **7.1× less CPU · 0 MiB leak** |
| **OS Processes** | **1** | 7 (`DesktopApp` + CEF) | **7× fewer** |
| **OS Handles / Threads** | **391 / 35** | 6,682 / 223 | **17.1× fewer handles** |
| **GPU Scroll Frame Pacing (`--bench 300`)** | **`p50 = 6.92 ms` · `p99 = 7.11 ms`** (VSync-synced to test monitor; headless `p99 = 1.24 ms`) | — | Smooth across 60–240 Hz+ / VRR |

### Barebone (0 games, fresh profile)

| Metric | PlayCaddy `v0.1.0` | Playnite Barebone | Improvement |
|---|---:|---:|---|
| **Cold startup → visible window** | **345 ms** | 2,486 ms | **7.2× faster** |
| **Private Working Set** | **50.7 MiB** | 135.0 MiB | **2.7× less (-62.5%)** |
| **Processes / OS Handles** | **1 / 379** | 5 / 3,773 | **10× fewer handles** |
| **Foreground Idle CPU** | **0.52%** | 3.58% | **6.9× less CPU** |
| **Portable download / binary size** | **9.3 MiB zip** (`18.7 MiB` exe) | — | Single native executable |

> **GPU driver tip (AMD Adrenalin):** Keep PlayCaddy on the default/standard graphics profile (`Default` / `Predeterminado`). Enabling per-app Anti-Lag + RSR + AFMF on a desktop launcher causes the driver's frame-pacing loop to spin CPU while idle.

---

## Easy Install — Humans (30 seconds)

1. Download **`PlayCaddy-v0.2.0-win-x64.zip`** from [GitHub Releases](https://github.com/Heeervas/playcaddy/releases/tag/v0.2.0).
2. Extract anywhere (e.g., `C:\Tools\PlayCaddy` or `%LOCALAPPDATA%\Programs\PlayCaddy`) — 100% portable, no installer required.
3. Run **`PlayCaddy.exe`**.
4. Follow the built-in **3-step onboarding** in **Inicio**:
   - **Step 1:** Select your game stores — or click **Abrir migración** if you are switching from Playnite.
   - **Step 2:** Review the curated recommended plugin stack and toggle any plugin on/off in 1 click.
   - **Step 3:** Review the 4 recommended free API keys (Steam, IGDB/Twitch, SteamGridDB, GG.deals) and click **Sincronizar biblioteca ahora**.

> Your profile stays local in `%LOCALAPPDATA%\PlayCaddy` (or any directory passed via `--data-dir <path>`). API keys and store tokens are sealed with Windows DPAPI.

---

## Easy Install — AI Agents (Claude Code, Codex, Antigravity, Pi, OpenClaw)

PlayCaddy is designed to be **agent-friendly out of the box**: verified release checksums, deterministic CLI flags, read-only Playnite migration, a standalone [MCP server (`PlayCaddy.Mcp`)](playcaddy-mcp/README.md), and a machine-readable [plugin marketplace (`registry.json`)](https://github.com/Heeervas/playcaddy-plugins/blob/main/registry.json).

### 1. One-shot PowerShell install with SHA-256 verification (Windows x64)

```powershell
$ver = "v0.2.0"
$dest = "$env:LOCALAPPDATA\Programs\PlayCaddy"
$base = "https://github.com/Heeervas/playcaddy/releases/download/$ver"
New-Item -ItemType Directory -Force $dest | Out-Null
Invoke-WebRequest "$base/PlayCaddy-$ver-win-x64.zip" -OutFile "$env:TEMP\PlayCaddy.zip"
Invoke-WebRequest "$base/SHA256SUMS.txt" -OutFile "$env:TEMP\SHA256SUMS.txt"
$expected = (Select-String -Path "$env:TEMP\SHA256SUMS.txt" -Pattern "PlayCaddy-$ver-win-x64\.zip").Line.Split()[0].ToUpper()
$actual = (Get-FileHash "$env:TEMP\PlayCaddy.zip" -Algorithm SHA256).Hash.ToUpper()
if ($actual -ne $expected) { throw "SHA-256 mismatch: $actual != $expected" }
Expand-Archive -Path "$env:TEMP\PlayCaddy.zip" -DestinationPath $dest -Force
& "$dest\PlayCaddy.exe" --version
```

### 2. Copy-paste prompt for your AI coding agent

> Install PlayCaddy `v0.2.0` from `https://github.com/Heeervas/playcaddy/releases/tag/v0.2.0` into `%LOCALAPPDATA%\Programs\PlayCaddy`, verify `SHA256SUMS.txt`, and if I have an existing Playnite installation, close Playnite cleanly (`Playnite.DesktopApp.exe --shutdown`) and run a **read-only** migration using `PlayCaddy.Import` + `PlayCaddy.exe --import-playnite-creds` (never modify Playnite's folder). Then walk me through the free API keys in `docs/API-KEYS.md` and register `PlayCaddy.Mcp` in my MCP config.

### 3. CLI & Deep-Link Automation Reference

| Command | Purpose |
|---|---|
| `PlayCaddy.exe --data-dir <dir>` | Launch with an isolated or portable profile directory |
| `PlayCaddy.exe --fullscreen` | Start directly in controller-first 10-foot Fullscreen mode (`F11` toggles anytime) |
| `PlayCaddy.exe --import-playnite-creds [dir]` | Import saved store & metadata API keys from Playnite (read-only, DPAPI-sealed) |
| `PlayCaddy.exe --uri playcaddy://launch/<id>` | Launch a game by ID via single-instance IPC |
| `PlayCaddy.exe --bench 300` | Run 300-frame DirectX 12 scroll pacing benchmark on your display |
| `PlayCaddy.exe --version` | Print installed PlayCaddy version |

To query your game library from Claude Desktop, Codex, Pi, or Antigravity without opening the UI, configure [`PlayCaddy.Mcp`](playcaddy-mcp/README.md) (read-only stdio MCP server exposing 7 tools: search, game details, library stats, year-in-review wrapped, collections, play-next recommendations, and recent achievements).

---

## Migrating from Playnite (100% Read-Only)

PlayCaddy **never mutates Playnite's files**. Migration reads a closed Playnite folder (or backup snapshot), deep-copies mutable `ExtensionsData`, and can reuse immutable media (`library\files`, `ExtraMetadata`) via NTFS hardlinks:

1. **Close Playnite cleanly:** `Playnite.DesktopApp.exe --shutdown`
2. **Import your library** using the .NET 8 importer (see [migration contract](docs/contracts/import-v1.md)):
   ```powershell
   dotnet run --project importer/PlayCaddy.Import.csproj -c Release -- --source "C:\Path\To\Playnite" --out "%LOCALAPPDATA%\PlayCaddy"
   ```
3. **Import existing API keys & plugin credentials** (read-only, sealed with Windows DPAPI):
   ```powershell
   .\PlayCaddy.exe --import-playnite-creds "C:\Path\To\Playnite"
   ```
4. *(Optional)* In **Ajustes → Biblioteca y fuentes**, run **Buscar logotipos, tráileres y música (Playnite)** to index existing ExtraMetadata artwork, microtrailers, and music without moving files.

---

## Recommended Setup & Free API Keys

PlayCaddy works immediately with **zero API keys** (local store detection + Steam Store, GOG, PCGamingWiki metadata, and Steam trailers). Adding **4 free keys** unlocks full uninstalled Steam accounts, HD covers/heroes/logos, IGDB critic scores, achievements, and price deals:

- **Steam Web API** (`steamcommunity.com/dev/apikey`)
- **IGDB / Twitch** (`dev.twitch.tv/console/apps`)
- **SteamGridDB** (`steamgriddb.com/profile/preferences/api`)
- **GG.deals** (`gg.deals/api/`, optional)

Full step-by-step instructions: **[docs/API-KEYS.md](docs/API-KEYS.md)**.

---

## Plugins & Community Marketplace

PlayCaddy ships with **27 first-party plugin packages** covering 13 stores, 6 metadata & artwork providers, achievements, deals, mods, save backups (`Ludusavi`), `Sunshine` / Moonlight publishing, and `Rubylight` Level 1 integration.

- **One protocol, zero private hooks:** First-party and community plugins use the exact same JSON-RPC 2.0 protocol over stdio and auto-discover from `plugins/<slug>/plugin.toml`.
- **Browse or submit plugins:** **[Heeervas/playcaddy-plugins](https://github.com/Heeervas/playcaddy-plugins)** — official community marketplace with machine-readable `registry.json`, starter template, and automated PR validation.
- **Write your own plugin (humans & AI agents):** **[docs/PLUGIN-AUTHORING.md](docs/PLUGIN-AUTHORING.md)** · [Plugin Protocol v1 Contract](docs/contracts/plugin-v1.md).

---

## Key Features

- **Unified PC Game Library:** Desktop Views (Details, Cover Grid, Table) with a unified left dock (`Explorador` & `Filtros`), top-bar Activity monitor, and instant `F11` Fullscreen over one native DirectX 12 renderer and SQLite/FTS5 search index (with Roman↔Arabic and `&`↔`and` fuzzy matching).
- **Keyboard-First Power Controls:** Whole-view `Ctrl+A` selection, hold-`Ctrl` live shortcut cheat sheet, expanded `Ctrl+K` command palette, and editable artwork/metadata search with clickable near-match suggestions.
- **Smart Discovery (`¿A qué jugamos?`):** Adaptive quick-round recommender with franchise cooldown, *Me interesan* saved shortlist, inline *Evitar* filters, *Por jugar* ordered queue, Library Stats, and Year-in-Review Wrapped.
- **Console-Inspired Achievements, Saves & Personal Journal:** PlayStation-inspired achievement tiers with automatic post-game Steam refresh, post-game `Ludusavi` save backup prompts & restore, *Mi partida* notes/acquisition log, and duplicate-copy grouping.
- **Declarative TOML Themes + Theme Studio:** Live color/radius/surface customization with instant reset to base themes.
- **Desktop Power Tools:** Native OBS Now-Playing text output, link cleaner/walkthrough links, and [Flow Launcher](flow-launcher-plugin/README.md) / Flux Launcher search integration.

---

## Build from Source

On Windows 10/11 (x86-64-v3), install [Blood `v0.0.28`](https://github.com/anomalyco/blood/releases), Git, Clang 16+ with `lld-link`, MSVC x64 Build Tools, and the Windows SDK:

```powershell
blood check --frozen
blood build --frozen --release playcaddy.gui.main -o PlayCaddy.exe
.\PlayCaddy.exe --data-dir .\scratch\profile
```

Separate .NET 8 components:
- **Playnite Importer:** `dotnet build importer/PlayCaddy.Import.csproj -c Release`
- **MCP Server:** `dotnet publish playcaddy-mcp/PlayCaddy.Mcp.csproj -c Release --no-self-contained -o playcaddy-mcp/bin/server`
- **Flow Launcher Plugin:** see [`flow-launcher-plugin/README.md`](flow-launcher-plugin/README.md)

On Linux (check, lint, VM test suite & Lua plugin tests):

```bash
scripts/test.sh
scripts/test.sh --plugins
```

---

## FAQ

**Does PlayCaddy work on 60 Hz, 120 Hz, 144 Hz, 240 Hz, or VRR monitors?**
Yes. PlayCaddy syncs natively to whatever refresh rate your display runs at (60 Hz, 120 Hz, 144 Hz, 165 Hz, 240 Hz+, FreeSync, G-Sync). Its headless CPU frame time is `p99 = 1.24 ms`, leaving plenty of headroom even for 240–360 Hz+ displays. The `144 Hz` figure in the benchmark section simply reflects the monitor used during testing.

**Does migrating from Playnite change or delete anything in Playnite?**
No. The importer only reads from Playnite (never writes), deep-copies `ExtensionsData`, and leaves your Playnite installation untouched so you can compare both side by side safely.

**Does PlayCaddy use Electron or keep Chromium running in the background?**
No. PlayCaddy renders natively with DirectX 12 and uses Windows WinHTTP/Schannel + DPAPI. If a store login ever needs WebView2 on demand, that process is destroyed immediately after token capture (`0` idle browser processes).

**Does it work offline without creating a PlayCaddy account?**
Yes. PlayCaddy is 100% local-first. Your database, covers, playtime, notes, themes, and credentials stay on your PC.

---

## Credits & License

- **CustomNovaX** inspired PlayCaddy's desktop layout, and **Aniki ReMake** inspired its fullscreen console layout.
- [Roadmap](docs/ROADMAP.md) · [Plugin Authoring Guide](docs/PLUGIN-AUTHORING.md) · [API Keys Guide](docs/API-KEYS.md) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) · [MIT License](LICENSE)

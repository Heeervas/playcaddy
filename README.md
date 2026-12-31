# PlayCaddy

**Standalone, local-first, ultra-lightweight native GPU game launcher for Windows x64 — built to replace Playnite at 144 Hz without Electron or permanent Chromium.**

[![Release v0.1.0](https://img.shields.io/badge/release-v0.1.0-crimson)](https://github.com/Heeervas/playcaddy/releases/tag/v0.1.0)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Platform: Windows x64](https://img.shields.io/badge/platform-Windows%20x64-lightgrey)]()
[![Plugins Marketplace](https://img.shields.io/badge/plugins-playcaddy--plugins-emerald)](https://github.com/Heeervas/playcaddy-plugins)

Desktop + instant `F11` Fullscreen over **one** native D3D12 renderer, **one** SQLite database, **one** declarative TOML Theme Engine, and **26** sandboxed out-of-process plugins.

---

## Verified Benchmarks (`v0.1.0` vs Playnite)

Measured on Windows 11 (`2560×1440 @ 144 Hz`, RX 9070 XT stock profile, 12-thread CPU) on a real **2,576-game library (3,425 total)** and a clean **0-game barebone** profile. Memory is reported as **Private Working Set**; CPU % is reported as `% of 1 logical core` (and total 12-thread % in parentheses).

### Real Library (2,576 visible / 3,425 total games)

| Metric | PlayCaddy `v0.1.0` | Playnite (`--nolibupdate`) | Improvement |
|---|---:|---:|---|
| **Cold startup → visible window** | **2.41 s** | 8.74 s | **3.6× faster** |
| **Desktop RAM (Private WS)** | **92.6 MiB** | 537.4 MiB | **5.8× less (-82.8%)** |
| **Total Working Set** | **133.8 MiB** | 860.5 MiB | **6.4× less (-84.5%)** |
| **RAM while playing a game** | **12.5 MiB** | 527–552 MiB | **42× less (>515 MiB freed!)** |
| **Foreground Idle CPU** | **0.52%** (`0.04%` total) | 13.80% (`1.15%` total) | **26.5× less CPU** |
| **Interaction CPU (scroll + `F11` Fullscreen)** | **0.93%** (`+0.00 MiB` peak) | 6.61% | **7.1× less CPU · 0 MiB leak** |
| **OS Processes** | **1** | 7 (`DesktopApp` + CEF) | **7× fewer** |
| **OS Handles / Threads** | **391 / 35** | 6,682 / 223 | **17.1× fewer handles** |
| **144 Hz Scroll Frame Pacing (`--bench 300`)** | **`p50 = 6.92 ms` · `p99 = 7.11 ms`** | — | Locked to 144 Hz VSync (207 textures) |
| **Desktop ↔ Fullscreen (`F11` switch)** | **33 ms** (`0.033 s`, 1 proc) | 19,972 ms (`19.97 s`, 8 procs) | **605× faster** |
| **Metadata download throughput (5 providers)** | **1.42 s/game** (`42.3/min`, peak `163/min`, non-blocking) | 8.64 s/game median (`19.8 s` mean, modal-blocking) | **6.1× faster** (zero UI lock) |

### Barebone (0 games, fresh profile)

| Metric | PlayCaddy `v0.1.0` | Playnite Barebone | Improvement |
|---|---:|---:|---|
| **Cold startup → visible window** | **345 ms** | 2,486 ms | **7.2× faster** |
| **Private Working Set** | **50.7 MiB** | 135.0 MiB | **2.7× less (-62.5%)** |
| **Processes / OS Handles** | **1 / 379** | 5 / 3,773 | **10× fewer handles** |
| **Foreground Idle CPU** | **0.52%** | 3.58% | **6.9× less CPU** |
| **Portable download / binary size** | **9.3 MiB zip** (`18.7 MiB` exe) | — | Single native executable |

> **GPU driver tip (AMD Adrenalin):** Leave PlayCaddy on the default/standard graphics profile (`Predeterminado` / `Default`). Enabling per-app Anti-Lag + RSR + AFMF on a desktop launcher causes the driver's frame-pacing loop to spin CPU in idle.

---

## Easy Install — Humans (30 seconds)

1. Download **`PlayCaddy-v0.1.0-win-x64.zip`** from [Releases](https://github.com/Heeervas/playcaddy/releases/tag/v0.1.0).
2. Extract anywhere (e.g., `C:\Tools\PlayCaddy` or `%LOCALAPPDATA%\Programs\PlayCaddy`) — it is 100% portable.
3. Run **`PlayCaddy.exe`**.
4. Follow the built-in **3-step onboarding** in **Inicio**:
   - **Step 1:** Choose your game stores (or click **Abrir migración** if coming from Playnite).
   - **Step 2:** Review the curated recommended plugin stack (turn any plugin on/off in 1 click).
   - **Step 3:** See the 4 recommended free API keys (Steam, IGDB/Twitch, SteamGridDB, GG.deals) and click **Sincronizar biblioteca ahora**.

> All data stays local in `%LOCALAPPDATA%\PlayCaddy` (or any custom folder passed via `--data-dir <path>`). Credentials are sealed with Windows DPAPI — never stored in plaintext.

---

## Easy Install — AI Agents (Claude Code, Codex, Antigravity, Pi, OpenClaw)

PlayCaddy is built to be **agent-friendly from day 1**: deterministic CLI flags, read-only Playnite migration, a standalone [MCP server (`PlayCaddy.Mcp`)](playcaddy-mcp/README.md), and a self-contained Lua plugin SDK.

### 1. One-shot PowerShell install & SHA-256 verification (Windows x64)

```powershell
$ver = "v0.1.0"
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

> Install PlayCaddy `v0.1.0` from `https://github.com/Heeervas/playcaddy/releases/tag/v0.1.0` into `%LOCALAPPDATA%\Programs\PlayCaddy`, verify `SHA256SUMS.txt`, and if I have an existing Playnite installation, close Playnite cleanly (`Playnite.DesktopApp.exe --shutdown`) and run a **read-only** migration using `PlayCaddy.Import` + `PlayCaddy.exe --import-playnite-creds` (never modify Playnite's folder). Then help me configure the recommended free API keys from `docs/API-KEYS.md` and register `PlayCaddy.Mcp` in my MCP config.

### 3. Useful CLI & Deep-Link Automation

| Command | Purpose |
|---|---|
| `PlayCaddy.exe --data-dir <dir>` | Launch with an isolated or custom profile directory |
| `PlayCaddy.exe --fullscreen` | Launch straight into 10-foot Fullscreen mode (`F11` toggles anytime) |
| `PlayCaddy.exe --import-playnite-creds [dir]` | Import existing store/API keys from Playnite (read-only, DPAPI-sealed) |
| `PlayCaddy.exe --uri playcaddy://launch/<id>` | Launch a game by ID via single-instance IPC |
| `PlayCaddy.exe --bench 300` | Run 300-frame real GPU D3D12 scroll pacing benchmark |
| `PlayCaddy.exe --version` | Print installed PlayCaddy version |

To query your library from Claude Desktop, Codex, Pi, or Antigravity without opening the GUI, see [`playcaddy-mcp/README.md`](playcaddy-mcp/README.md) (read-only stdio MCP server with 7 tools: search, game details, stats, wrapped year, collections, play-next recommendations, and recent achievements).

---

## Migrating from Playnite (100% Read-Only)

PlayCaddy **never mutates Playnite's files**. Migration reads a closed Playnite directory (or snapshot), copies mutable `ExtensionsData`, and can reuse immutable media (`library\files`, `ExtraMetadata`) via NTFS hardlinks:

1. **Close Playnite cleanly** (`Playnite.DesktopApp.exe --shutdown`).
2. **Import your library** using the .NET 8 importer (see [migration contract](docs/contracts/import-v1.md)):
   ```powershell
   dotnet run --project importer/PlayCaddy.Import.csproj -c Release -- --source "C:\Path\To\Playnite" --out "%LOCALAPPDATA%\PlayCaddy"
   ```
3. **Import your saved API keys & credentials** (read-only, sealed with Windows DPAPI):
   ```powershell
   .\PlayCaddy.exe --import-playnite-creds "C:\Path\To\Playnite"
   ```
4. *(Optional)* In **Ajustes → Biblioteca y fuentes**, run **Buscar logotipos, tráileres y música (Playnite)** to index existing ExtraMetadata media without moving files.

---

## Recommended Setup & Free API Keys

PlayCaddy works out of the box with zero API keys (local store detection + Steam Store, GOG, PCGamingWiki metadata, and Steam trailers). Adding **4 free keys** unlocks full un-installed Steam libraries, high-res HD artwork, rich critic scores/genres, achievements, and price deals:

- **Steam Web API** (`steamcommunity.com/dev/apikey`)
- **IGDB / Twitch** (`dev.twitch.tv/console/apps`)
- **SteamGridDB** (`steamgriddb.com/profile/preferences/api`)
- **GG.deals** (`gg.deals/api/`, optional)

See the complete step-by-step guide in **[docs/API-KEYS.md](docs/API-KEYS.md)**.

---

## Plugins & Community Marketplace

PlayCaddy ships with **26 first-party plugin packages** (13 stores, 5 metadata/media providers, achievements, deals, mods, save backups, and Moonlight/Sunshine publishing). Every plugin is self-contained under `plugins/<slug>/` and auto-discovered via `plugin.toml`:

- **Zero private hooks:** first-party plugins use the exact same JSON-RPC 2.0 protocol over stdio as community plugins.
- **Out-of-process Lua sandbox:** Lua plugins run inside `PlayCaddy.exe --plugin-host` with explicit minimal capabilities (`net:https:...`, `games.read`, `ui.contribute`, etc.) and **zero modal window/dialog APIs**.
- **Browse or submit plugins:** **[Heeervas/playcaddy-plugins](https://github.com/Heeervas/playcaddy-plugins)** — official marketplace with all 26 first-party plugins, `registry.json`, starter template, and automated PR validation.
- **Write your own plugin (humans & agents):** **[docs/PLUGIN-AUTHORING.md](docs/PLUGIN-AUTHORING.md)** + [Plugin Protocol v1 Contract](docs/contracts/plugin-v1.md).

---

## Highlights & Native Features

- **Desktop + Instant `F11` Fullscreen** sharing one native D3D12 GPU renderer, one SQLite/FTS5 DB, and declarative [TOML Themes](docs/contracts/theme-v1.md) (with live Theme Studio).
- **Hub & Discovery (`¿A qué jugamos?`):** adaptive quick-round recommender with franchise cooldown, *Me interesan* list, inline *Evitar* filters, Year-in-Review wrapped stats, PlayStation-inspired achievement tiers, and ordered *Por jugar* queue.
- **Zero Focus Theft & Game-Time Sleep:** drops to **~12.5 MiB RAM** and **~0.6% CPU** while you play; auto-marks games as Played after valid sessions and refreshes Steam achievements silently post-session.
- **Duplicate Grouping, Native OBS Now-Playing, Link Cleaner & Flow/Flux Launcher integration.**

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

## Credits & License

- **CustomNovaX** inspired PlayCaddy's desktop layout, and **Aniki ReMake** inspired its fullscreen console layout.
- [Roadmap](docs/ROADMAP.md) · [Plugin Authoring Guide](docs/PLUGIN-AUTHORING.md) · [API Keys Guide](docs/API-KEYS.md) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) · [MIT License](LICENSE)

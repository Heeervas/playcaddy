# Recommended Setup & Free API Keys Guide

PlayCaddy works out of the box with **zero API keys**: local store scanners detect installed games automatically, and `steam-metadata`, `gog-metadata`, `pcgamingwiki-metadata`, `steam-trailers`, and `gamepass-catalog` require no credentials.

Adding **4 free API keys** unlocks full un-installed Steam libraries, high-resolution covers/heroes/logos, IGDB critic scores and release metadata, Steam achievements, and deal tracking.

All keys are **encrypted locally using Windows DPAPI** (bound to your Windows user account) and are never written in plaintext to logs or exports.

---

## Recommended Plugin Stack

This is the curated preset pre-selected in PlayCaddy's built-in 3-step onboarding (you can toggle any plugin on or off at any time under **Ajustes → Integraciones y salud**):

### Stores (Enabled by default)
- `steam-library` — Installed games + full Steam account (with Steam Web API key)
- `epic-library`, `gog-library`, `ea-library`, `xbox-library`, `amazon-library`, `itch-library`, `riot-library`, `rockstar-library`, `oculus-library` — Local installed game detection

### Metadata, Artwork, Achievements & Deals (Enabled by default)
| Plugin | API Key Needed? | What it adds |
|---|---|---|
| `steam-metadata` | None | Descriptions, tags, Steam reviews, DLC |
| `gog-metadata` | None | GOG descriptions, genres, DLC |
| `pcgamingwiki-metadata` | None | PC technical specs, controller support, fixes |
| `steam-trailers` | None | Fullscreen microtrailers & gameplay videos |
| `gamepass-catalog` | None | Active PC Game Pass catalog badges |
| `igdb-metadata` | Free Twitch app | Rich metadata, critic/community scores, dates, genres, series |
| `steamgriddb` | Free key | Vertical 600×900 covers, wide hero art, transparent logos |
| `success-story` | Free Steam key | Steam achievements, icons, global rarity, post-game auto-refresh |
| `gg-deals` | Free key (optional) | Current deals & historical lows |

### Optional Plugins (Off by default — enable in 1 click if needed)
- `playstation-library`, `battlenet-library`, `ubisoft-library` — Account-based store libraries
- `nexus-mods` — Mod counts per game (free Nexus API key)
- `screenscraper-metadata` — Retro / console ROM metadata (free ScreenScraper account)
- `ludusavi` — Save-game backups (local Trusted Worker; requires `ludusavi` binary)
- `sunshine` — Publish games to Sunshine for Moonlight streaming (local Trusted Worker)

---

## How to Get the 4 Recommended Free API Keys

### 1. Steam Web API Key (Most Important)
- **Unlocks:** Your complete Steam library (including uninstalled games) in `steam-library` and achievements/rarity in `success-story`.
- **Where:** [https://steamcommunity.com/dev/apikey](https://steamcommunity.com/dev/apikey)
- **Steps:**
  1. Sign in with your Steam account.
  2. Enter any placeholder domain name (e.g., `localhost` or `playcaddy.local`).
  3. Agree to the Steam Web API Terms and copy the generated 32-character key.
  4. In PlayCaddy, open **Ajustes → Integraciones y salud → Steam Library** (and **Success Story**), paste the key, and click **Guardar**. (Also enter your SteamID64 — found in your Steam profile URL or via `steamid.io`.)

### 2. IGDB / Twitch Credentials (`Client ID` + `Client Secret`)
- **Unlocks:** Complete metadata, critic & community scores, release dates, franchises/series, and artwork for any PC or console game via `igdb-metadata`.
- **Where:** [https://dev.twitch.tv/console/apps](https://dev.twitch.tv/console/apps)
- **Steps:**
  1. Sign in with a Twitch account (2FA must be enabled on Twitch).
  2. Click **Register Your Application**.
  3. Name: `PlayCaddy`, OAuth Redirect URL: `http://localhost`, Category: `Application Integration`.
  4. Open the created app → copy the **Client ID** and click **New Secret** to generate your **Client Secret**.
  5. In PlayCaddy, open **Ajustes → Integraciones y salud → IGDB Metadata**, paste both values, and save.

### 3. SteamGridDB API Key
- **Unlocks:** Crisp vertical covers, wide hero backdrops, and transparent game logos in `steamgriddb`.
- **Where:** [https://www.steamgriddb.com/profile/preferences/api](https://www.steamgriddb.com/profile/preferences/api)
- **Steps:**
  1. Sign in with Steam on SteamGridDB.
  2. Click **Generate API Key** and copy it.
  3. Paste into **Ajustes → Integraciones y salud → SteamGridDB** in PlayCaddy.

### 4. GG.deals API Key *(Optional)*
- **Unlocks:** Historical low prices and active store deals in `gg-deals`.
- **Where:** [https://gg.deals/api/](https://gg.deals/api/)
- **Steps:**
  1. Sign in on GG.deals and request/copy your personal API key.
  2. Paste into **Ajustes → Integraciones y salud → GG.deals** in PlayCaddy.

---

## Migrating Existing Keys from Playnite

If you already configured Steam, IGDB, SteamGridDB, or other extension keys in Playnite, you don't need to copy them by hand:

```powershell
PlayCaddy.exe --import-playnite-creds "C:\Path\To\Playnite"
```

PlayCaddy reads Playnite's `ExtensionsData` **read-only**, maps supported credentials, seals them with Windows DPAPI into your PlayCaddy profile, and never modifies a single Playnite file. See [docs/contracts/playnite-creds-v1.md](contracts/playnite-creds-v1.md) for the exact mapping and safety rules.

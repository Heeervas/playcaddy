# Flow Launcher Enhanced Integration Contract — Frozen v1

**Frozen v1** following Wave 1–6 implementation verification. The atomic fallback projection is `flow.json` in the PlayCaddy profile.

## 1. Two Components
1. The app itself: it publishes the atomic JSON search projection after every change of the library (used when PlayCaddy is closed). `/plugins/flow-exporter/` can write the same file, but nothing asks it to.
2. `/flow-launcher-plugin/`: Native C# Flow Launcher plugin (`pc` default keyword, configurable) querying PlayCaddy over **local per-user IPC** when running, seamlessly falling back to the last atomic projection when closed.

## 2. Query & UX Capabilities
- `pc <query>`: Fuzzy title + alias search.
- `pc !installed <query>`: Installed games only.
- `pc !fav <query>`: Favorites filter (composable: `pc !fav !installed <query>`).
- Result row displays: cover/icon, store badge, installed status, playtime, **HLTB main/extra duration**, and favorite star.
- Actions: **Launch game** (Enter), **Open details in Desktop**, **Open in Fullscreen**, **Toggle favorite**. When PlayCaddy is closed, actions bootstrap it via typed `playcaddy://` deep links.
- Hard rule: Flow Launcher NEVER writes directly to PlayCaddy's SQLite database.

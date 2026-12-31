# Writing & Publishing a PlayCaddy Plugin

PlayCaddy uses **one unified plugin protocol** for both first-party and community plugins — zero private hooks, zero in-process third-party code, and zero modal pop-ups.

- **Formal specification:** [Plugin Protocol v1 Contract](contracts/plugin-v1.md)
- **Official Marketplace & Community PRs:** [https://github.com/Heeervas/playcaddy-plugins](https://github.com/Heeervas/playcaddy-plugins)
- **Copy-ready Starter Template:** [`TEMPLATE/hello-plugin/`](https://github.com/Heeervas/playcaddy-plugins/tree/main/TEMPLATE/hello-plugin)

---

## 1. Architecture in 30 Seconds

- Every plugin is a self-contained directory at `plugins/<slug>/`.
- PlayCaddy discovers plugins automatically from `plugin.toml` — no central registration file.
- **Sandboxed Lua (`runtime = "lua"` — recommended):** runs out-of-process inside `PlayCaddy.exe --plugin-host` over **JSON-RPC 2.0 on stdio**. Network, filesystem, and library access are capability-gated by the host broker.
- **Trusted Worker (`runtime = "trusted-worker"`):** for external executables (e.g., `ludusavi`, `sunshine`); requires explicit user consent bound to executable SHA-256.
- **Zero Focus Theft:** plugins have **no** modal dialog or window API. Long-running work reports progress to the passive Activity Drawer, and UI data renders through declarative UI slots (`ui.contribute`).

---

## 2. Directory Layout

```text
plugins/<slug>/
├── plugin.toml          # Manifest: id, version, runtime, capabilities, actions, settings
├── src/
│   └── main.lua         # JSON-RPC handler implementation using the host `caddy` kit
├── tests/
│   └── test_main.lua    # Standalone Lua unit tests (runs with scripts/test.sh --plugins)
├── README.md            # What the plugin does, settings/API keys, permissions
└── LICENSE              # SPDX license (MIT recommended)
```

Rules:
- `<slug>` must be lowercase ASCII `[a-z0-9-]+` and match `id` in `plugin.toml`.
- Never import another plugin's source files or PlayCaddy Core internals.
- Never bundle personal data, API keys, `.sqlite` files, or compiled binaries inside a Lua plugin.

---

## 3. Minimal `plugin.toml`

```toml
[plugin]
id = "my-cool-plugin"
name = "My Cool Plugin"
version = "0.1.0"
protocol = 1
runtime = "lua"
entry = "src/main.lua"

[permissions]
capabilities = ["games.read", "kv.own", "ui.contribute", "net:https", "auth:example"]
network = ["api.example.com"]

[activation]
events = ["metadata.resolve_batch_requested"]
actions = ["my-cool-plugin.refresh"]

[[ui]]
slot = "game.context_actions"
component = "actions"

[[ui]]
slot = "game.badges"
component = "badges"

[[settings]]
key = "api_key"
label = "Example API Key"
kind = "secret"
provider = "example"
hosts = ["api.example.com"]
send = "bearer"
```

### Capability Guidelines (Principle of Least Privilege)
Only request capabilities your plugin actually uses:
- `games.read` — Read game summaries/details from SQLite via the broker
- `games.propose` — Propose library/metadata updates (never raw SQL writes)
- `media.import` — Submit downloaded artwork URLs/bytes to PlayCaddy's media pipeline
- `achievements.write` / `hltb.write` / `collections.write` / `duplicates.propose`
- `kv.own` — Namespaced key-value storage private to your plugin
- `ui.contribute` — Return declarative UI components for detail panels/badges
- `net:https:<exact-host>` — Outbound HTTPS via WinHTTP/Schannel to **exact** whitelisted hostnames only (no wildcards, no private/LAN IPs unless explicitly needed)
- `auth:<provider>` — Request a DPAPI-sealed secret/token via the host auth broker (never store raw secrets in `kv.own`)

---

## 4. Writing `src/main.lua` with the `caddy` Kit

PlayCaddy injects the `caddy` helper library into the Lua sandbox (see [`core/plugin-host/`](../core/plugin-host/) and [`docs/contracts/plugin-v1.md`](contracts/plugin-v1.md) for all methods):

```lua
local caddy = require("caddy")

caddy.serve({
  ["plugin.init"] = function(_params)
    return { ok = true }
  end,

  ["ui.render"] = function(params)
    local game_id = params.game_id
    if not game_id then
      return { components = {} }
    end
    local saved = caddy.call("kv.get", { key = "note:" .. tostring(game_id) })
    if not saved or not saved.value then
      return { components = {} }
    end
    return {
      components = {
        {
          kind = "metadata_rows",
          rows = {
            { label = "Example", value = tostring(saved.value) },
          },
        },
      },
    }
  end,

  ["action.invoke"] = function(params)
    if params.action_id ~= "refresh_one" then
      return { ok = false, error = "unknown action" }
    end
    local game = caddy.call("games.get", { game_id = params.game_id })
    -- Perform capability-checked HTTP call via host WinHTTP broker:
    local resp = caddy.call("http.request", {
      method = "GET",
      url = "https://api.example.com/v1/lookup?title=" .. caddy.url_encode(game.name or ""),
    })
    if resp.status == 200 then
      caddy.call("kv.set", { key = "note:" .. tostring(params.game_id), value = "Verified" })
      return { ok = true, message = "Updated " .. (game.name or "") }
    end
    return { ok = false, error = "HTTP " .. tostring(resp.status) }
  end,
})
```

### Real Examples Already in This Repo
- **Minimal metadata without API key:** [`plugins/pcgamingwiki-metadata/`](../plugins/pcgamingwiki-metadata/)
- **Artwork & API key via host broker:** [`plugins/steamgriddb/`](../plugins/steamgriddb/)
- **Post-game event subscriber (`game.session_ended`):** [`plugins/success-story/`](../plugins/success-story/)
- **Store scanner + library sync:** [`plugins/epic-library/`](../plugins/epic-library/) or [`plugins/steam-library/`](../plugins/steam-library/)
- **Zero-network local plugin:** [`archived-plugins/simple-game-import/`](../archived-plugins/simple-game-import/)

---

## 5. Testing Your Plugin

Write deterministic tests in `tests/test_main.lua` using stubbed `caddy.call` responses (never make live network calls in unit tests):

```bash
# Run all plugin test suites (Linux/WSL):
scripts/test.sh --plugins
```

To test live inside PlayCaddy on Windows:
1. Copy `plugins/<slug>/` into `<PlayCaddyFolder>\plugins\<slug>\`.
2. Restart PlayCaddy.
3. Enable the plugin under **Ajustes → Integraciones y salud** and inspect logs in **Ajustes → Diagnóstico → Abrir carpeta de logs** (`playcaddy.log`).

---

## 6. Submitting to the Official Marketplace (`playcaddy-plugins`)

Want to share your plugin with the community?

1. Fork **[https://github.com/Heeervas/playcaddy-plugins](https://github.com/Heeervas/playcaddy-plugins)**.
2. Copy `TEMPLATE/hello-plugin/` to `plugins/<your-slug>/` and implement your plugin + tests.
3. Run `python3 scripts/build_registry.py --write` to update `registry.json`.
4. Open a Pull Request — GitHub Actions automatically validates your `plugin.toml`, capability declarations, forbidden files, and `registry.json` integrity.

### Tip for AI Agents Building a Plugin
Read `docs/contracts/plugin-v1.md` + `plugins/pcgamingwiki-metadata/src/main.lua`, scaffold under `plugins/<slug>/`, stub all HTTP/broker calls in `tests/test_main.lua`, run `scripts/test.sh --plugins`, and verify `python3 scripts/build_registry.py --check` before opening the PR.

# Plugin Protocol — Frozen v1

**Frozen v1** following Wave 1–6 implementation verification. Provider-scoped `auth:<provider>` grants authorize `auth.request` only for that provider; `details.<section>` targets a known theme section.

## 1. Manifest (`plugins/<slug>/plugin.toml`)
Every plugin lives in its own self-contained package under `/plugins/<slug>/` with zero imports of Core internals or sibling plugins. Auto-discovered via `plugin.toml`.

```toml
[plugin]
id = "hltb"
name = "HowLongToBeat"
version = "1.0.0"
protocol = 1
runtime = "lua" # "lua" | "trusted-worker"
entry = "src/main.lua"

[permissions]
capabilities = ["games.read", "hltb.write", "kv.own", "jobs.schedule", "ui.contribute"]
network = ["howlongtobeat.com"]

[activation]
events = ["game.imported", "game.metadata_changed"]
actions = ["hltb.refresh"]

[[ui]]
slot = "details.hltb"
component = "duration-summary"
```

## 2. Execution & Trust Classes
- **`lua` (42 default shareable plugins):** Runs out-of-process via `playcaddy.exe --plugin-host`, spawned on demand and terminated after idle timeout (`0` idle processes). Restricted Lua environment (no raw `io`, `os`, FFI, sockets, or shell) + host-enforced capability broker + Windows Job Object + headless/hidden desktop containment.
- **`trusted-worker` (4 explicit external workers: `play-state`, `xbox-library`, `ludusavi`, `sunshine`):** Same JSON-RPC 2.0/stdio contract, explicitly labeled **"full access / trusted"** (Job Object provides cleanup/resource bounds, never mislabeled as a security sandbox).

## 3. Wire Protocol (JSON-RPC 2.0 over stdio)
- UTF-8 NDJSON (one message per line). `stdout` reserved for RPC; `stderr` for structured logs.
- Version handshake, correlation IDs, deadlines, cancellation (`cancel`), bounded payload sizes, idempotency keys on writes, and broker-issued handles for large media (never base64 blobs).
- **Host → Plugin:** `initialize`, `library.sync`, `metadata.resolve`, `action.invoke`, `job.run`, `ui.resolve`, `shutdown`.
- **Plugin → Host:** `games.query`, `games.propose`, `collections.update`, `sessions.query`, `achievements.upsert`, `hltb.upsert`, `duplicates.propose`, `media.import`, `media.transform`, `http.request`, `auth.request`, `fs.read`, `fs.write`, `tool.run`, `kv.get`, `kv.set`, `jobs.enqueue`, `jobs.progress`, `ui.publish`, `launch.request`.

## 4. Declarative UI & Anti-Focus-Theft Invariant
- Slots: `home.sections`, `sidebar.items`, `details.<section>`, `game.context_actions`, `game.badges`, `search.filters`, `settings.<plugin>`, `activity.entries`, `fullscreen.home`, `fullscreen.game`.
- Components: `text`, `metadata-rows`, `badges`, `list`, `cards`, `gallery`, `progress`, `duration-summary`, `table`, `actions`.
- **Hard ban:** No plugin-created windows, no modal dialogs, no HTML injection, no executable UI callbacks, and **no private APIs for first-party plugins**.

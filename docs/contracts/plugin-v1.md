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

### Settings and keys
What a plugin needs from him is a field in its card in the settings:

```toml
[[settings]]
key = "api_key"
label = "Clave de GG.deals"
kind = "secret"            # "secret" | "text" | "file" | "folder"
provider = "gg-deals"      # the rest only for what the app adds to requests
hosts = ["api.gg.deals"]   # each one also in `network`
send = "query:key"         # "query:NAME" | "header:NAME" | "bearer" | "twitch"
```

- A `secret` always has `provider`, `hosts` and `send`, and `auth:<provider>` among its capabilities. It is sealed for his Windows user and the plugin never receives it. The card shows only whether there is one, and lets him replace or remove it. Where there is no such sealing, it is not stored at all. It has at least 4 characters. It is tied to the `provider`, `hosts` and `send` it was typed for: if an update of the plugin changes them, he is asked for it again.
- A `text` may have them too, when a provider wants a value that is not secret, such as a user name. It is stored and shown as he typed it.
- **What the plugin gets:** `initialize` carries `{"protocol":1,"settings":{...}}` with the values of its fields that are not secret, by their `key`; an empty field is left out, and a plugin without fields gets an empty object. In Lua it is the parameter of the optional function `initialize`. When he changes a field, the plugin is asked again what it shows.
- `file` and `folder` are paths that exist when he stores them.
- `send = "twitch"` is for a `client_id` (`text`) and a `client_secret` (`secret`) with which the app itself gets a token. The token stays in memory. The request carries it with `Client-ID`; if Twitch does not accept his values the plugin gets the status 401.
- Several fields with the same `provider` are all added by its one handle.

## 2. Execution & Trust Classes
- **`lua` (42 default shareable plugins):** Runs out-of-process via `playcaddy.exe --plugin-host`, spawned on demand and terminated after idle timeout (`0` idle processes). Restricted Lua environment (no raw `io`, `os`, FFI, sockets, or shell) + host-enforced capability broker + Windows Job Object + headless/hidden desktop containment.
- **`trusted-worker` (4 explicit external workers: `play-state`, `xbox-library`, `ludusavi`, `sunshine`):** Same JSON-RPC 2.0/stdio contract, explicitly labeled **"full access / trusted"** (Job Object provides cleanup/resource bounds, never mislabeled as a security sandbox).

## 3. Wire Protocol (JSON-RPC 2.0 over stdio)
- UTF-8 NDJSON (one message per line). `stdout` reserved for RPC; `stderr` for structured logs.
- Version handshake, correlation IDs, deadlines, cancellation (`cancel`), bounded payload sizes, idempotency keys on writes, and broker-issued handles for large media (never base64 blobs).
- **Host → Plugin:** `initialize`, `library.sync`, `metadata.resolve`, `action.invoke`, `job.run`, `ui.resolve`, `shutdown`.
- **Plugin → Host:** `games.query`, `games.propose`, `collections.update`, `sessions.query`, `achievements.upsert`, `hltb.upsert`, `duplicates.propose`, `media.import`, `media.transform`, `http.request`, `auth.request`, `fs.read`, `fs.write`, `tool.run`, `kv.get`, `kv.set`, `jobs.enqueue`, `jobs.progress`, `ui.publish`, `launch.request`.

### What a plugin is asked
- Before anything else `initialize`, with `protocol` and `settings`.
- Every other request is one JSON object. It carries `now_s` and `generated_at` (the time, because Lua has no clock), `request_id`, `job_id` and `kind`.
- `action.invoke`: `action_id` and, when he pressed it on a game, `game_id`. With the permission `games.read` also `game`, the row `games.query` gives for it.
- `library.sync` and `metadata.resolve`: the same, without an action.
- `job.run`: a job the plugin queued itself. `kind` is its own name for it and `payload` what it stored.
- `ui.resolve`: `slot` and, for the slots about a game, `game_id` and `game` in the same way. It is asked when he stops on a game, opens its menu or opens the plugin's card in the settings (`settings.<plugin>`, without a game), and again after a job of the plugin ends or the library changes. An action it offers is one of `actions` in the manifest, or one of them with something added after a dot (`duplicates.switch_copy.launch.9`). The answer is `{"slot","component","payload"}` or `null` for nothing to show. The plugin of a store (its `id` ends in `-library` and it has `games.propose`) is asked only about games that come from it. Only `games.query`, `sessions.query` and `kv.get` are answered meanwhile: to show something is only to look.
- The answer to work is any JSON. `{"ok":false,"error":"..."}` is a failed job, and `error` is shown to him.
- `{"ok":false,"retry_after_s":N}` asks for later: the job goes back to the queue for N seconds (1 to 3600; anything else is cut to that) and loses none of its attempts. The plugin's other background jobs wait with it, but not what he asks himself, also after PlayCaddy is closed and opened; other plugins go on. He reads one line for the plugin, "MobyGames pide esperar 40 s". A job put off for 24 hours fails.

### What the app answers
| Method | Answer |
| --- | --- |
| `games.query` | `{"games":[...],"has_more","total","revision"}`, in `id` order. Asks: `game_id`, `game_ids`, `store_game_id`, `after_id`, `offset`, `limit`, `fields`, `include_hidden`, `hide_secondary_duplicates`, `include_duplicates`, `include_media`, `include_links`. A page ends early, with `has_more`, before it passes 900 KB. A row leaves out what is unknown. `sources` lists each store once, under the library plugin's own id. |
| `sessions.query` `{"year"}` | `{"sessions":[{"game_id","year","month","duration_s"}],"has_more":false}` |
| `kv.get` | `{"value":...}`, `null` when nothing is stored |
| Every write | `{"ok":true,"accepted":true}`, only after its commit. `games.propose` adds `game_id`, or `game_ids` for a list. `kv.set` adds `stored`. A `null` value deletes the key. |
| `achievements.upsert` | Empty means unknown, and unknown never erases: an empty field keeps the stored value. Only an achievement reported locked loses its `unlocked_at`. |
| `duplicates.propose` | A group with 2 to 256 copies, one of them shown. With an empty `member_game_ids` it dissolves the group that this plugin made under that `group_key`, and every copy is shown again; a key it does not know, or of someone else, is a success that does nothing. |
| `jobs.enqueue` | `{"ok":true,"accepted":true,"queued":true,"job_id"}`. At most 200 wait for one plugin. |
| `http.request` | `{"status_code","body"}`, whatever the status. `body` is text, or a list of bytes when it is not UTF-8. `retry_after_ms` and `headers` (`retry-after`, `x-rl-*`) only when the server sent them; cookies never. Asks: `url`, `method` (`GET` or `POST`), `body` (text up to 8 KB, only for `POST`), `auth_handle`, `headers` (`Accept`, `Authorization`; the second not together with a handle), `timeout_ms` (1 to 10 seconds), `max_response_bytes` (at most 900,000). |
| `jobs.progress` | `{"ok":true,"accepted":true}`. Asks: `current`, `total` or `percent`, and `message`, the sentence he reads in Actividad. Without one he reads `status`. |
| `media.import` | `{"ok":true,"accepted":true,"imported":true,"media_id"}`, or `"kept":true` when the picture he has stays; then nothing is downloaded. Asks: `game_id`, `role`, `url`, `idempotency_key`. |
| `auth.request` | `{"ok":true,"handle":"..."}`, or `{"ok":false,"missing":true}` when a field of that provider is empty. Asks: `provider`, `"interactive":false`; `kind` is optional. A provider without fields in the manifest, and `flow = "system_browser"` until the stores' own sign-in exists, answer `unsupported`; if the job then fails he reads that signing in there is not possible yet. |

- **Handles:** a handle is a word that means something only for that plugin and in that job. `http.request` with it in `auth_handle` gets the stored values added by the app, after checking the host against their `hosts`. The address must not have a parameter with the same name already. Never after a redirect to another host. They are in no log, error, reply or stored job, and a reply that repeats a secret has it blanked (`***`); values that are not secret are not blanked. If a job fails after `"missing":true`, he reads the app's own sentence, which names the field and where to fill it in, and the job is not tried again.
- **Web:** only GET and POST over HTTPS, only to hosts in `network`. Up to 3 redirects, none for POST; each new address is checked the same way, and `Authorization` is dropped when the host changes.
- **Pictures:** the bytes decide what a file is, not its address nor its `mime`. PNG, JPEG and WebP up to 16 MB; MP4 and WebM for `trailer`, `microtrailer` and `video` up to 64 MB. A new picture is a new file, never written over the old one. Screenshots are added; every other role has one.
- `media` rows have `id`, `role`, `storage`, `origin` and `mime`. The size in pixels is not known.
- **Refusals:** a JSON-RPC error with code -32001 whose `message` is one of the words below and nothing else. The same for Lua and for the workers. In Lua the call fails with that word: `local ok, reason = pcall(host_call, method, params)`. The words stay the same; new ones may come, so treat an unknown one as `failed`.

| Word | Meaning |
| --- | --- |
| `permission_denied` | The manifest does not have the permission |
| `host_not_allowed` | The address, or the one it redirects to, is not in `network` |
| `invalid_params` | Something in the request is missing or wrong |
| `not_found` | There is no such game, group or address |
| `unsupported` | The method, or this use of it, does not exist or is not ready yet |
| `too_large` | The request or its answer does not fit |
| `bad_media` | The bytes are not a picture or a video that PlayCaddy can show |
| `rate_limited`, `server_error` | Only for `media.import`: the server said to wait, or answered with an error. `http.request` gives the status instead |
| `offline` | The server did not answer |
| `busy` | Too many jobs of this plugin are waiting |
| `not_now` | Not while the plugin is asked what it shows |
| `cancelled` | He cancelled the job or turned the plugin off |
| `failed` | The app could not do it |

- One write is one transaction. The same `idempotency_key` again from the same job gets the first answer and changes nothing.
- **What he wrote wins.** A field he edited by hand is never changed by a plugin, even when he left it empty. A plugin fills empty fields and updates the ones it filled itself. What came from Playnite or another plugin changes only through an action he pressed.
- **One copy of a group is always shown**, unless he hid them all. When the shown one is removed or hidden, another takes its place: first one that is installed, then the oldest in the library.
- **Which game a store means:** the same store and the same id. The title only joins two forms of id of one store (`id_form` in `core/db/plugin_writes.blood` lists them): an imported `CONSOLE_…` and a package family, a list of trophies and a game. A game that already has another id of the same form is another game.
- A game he removed is not added again by a sync. When a title fits several imported copies in this way, nothing is added either. Both are answered without a `game_id`.
- **What a proposed game opens:** an `actions` entry of type `url` opens an address of a known store (`steam:`, `com.epicgames.launcher:` and the others the app itself can start). One of type `file` opens a program of his PC and needs the permission `launch.propose`.
- Without `launch.propose`, a `url` entry has to start a game of the plugin's own store, and name an id of that same proposal. Any other makes the whole proposal `invalid_params`.
- `install_directory` is a full path with its drive letter. A network path, `\\?\`, `..` and anything inside PlayCaddy's own folders are left out, and the rest of the proposal counts.
- A proposal may carry several ids of the same copy: all are kept, except those of a copy he removed or of another game.
- `jobs.enqueue` refuses the kinds that the app uses itself, and any that starts with `note.`.
- A `media.import` sent again under the same key leaves no second file and shows nothing new.
- Dates in seconds count from 1950 to 2100; any other is left out.
- A write that arrives after he cancelled the job or turned the plugin off is refused and changes nothing.

### How long it lives
At most two children at once; the second is only for what he asks himself. **His actions for one plugin run one at a time, in the order he asked for them**, so an action may read a value, change it and store it. One that waits to be tried again does not hold back the next. Actions of different plugins run side by side, and so may an action and a background job of the same plugin. A job has 180 seconds, `ui.resolve` has 10, and a call has 10 million Lua steps, so longer work is a chain of jobs. While a game runs, everything but his own actions waits. A child is told `shutdown` when its work is done and is ended after one second. Cancelling, turning the plugin off or closing the app ends it at once; closing gives the job back to the queue.
- A request to the web that a plugin makes in the 250 ms after he cancels may still leave: that is how often the app looks.
- One of his actions that failed and is tried again goes before the newer ones that wait.

A plugin with `library.sync_requested` in `events` gets the button "Actualizar la biblioteca" on its card, made by the app, so it needs none of its own. It queues one `library.sync`; while that waits or runs, another press queues nothing.

## 4. Declarative UI & Anti-Focus-Theft Invariant
- Slots: `home.sections`, `sidebar.items`, `details.<section>`, `game.context_actions`, `game.badges`, `search.filters`, `settings.<plugin>`, `activity.entries`, `fullscreen.home`, `fullscreen.game`. On the page of a game, `game.badges` and `details.<section>` are drawn at the end, one group for each plugin with its badges first; a plugin that answers late goes after those already shown.
- Components: `text`, `metadata-rows`, `badges`, `list`, `cards`, `gallery`, `progress`, `duration-summary`, `table`, `actions`.
- `actions` is `{"actions":[{"id","label","on"}]}`. `on` only for an option that is on or off now: it is drawn with a tick, and in the menu of a game he can press several. In that menu a plugin with one entry has a line of its own, and one with several opens them under its name. Keep a label under 40 letters. When an action ends, its `message` or its `error` is shown to him after the name of the plugin, in one line.
- **Hard ban:** No plugin-created windows, no modal dialogs, no HTML injection, no executable UI callbacks, and **no private APIs for first-party plugins**.

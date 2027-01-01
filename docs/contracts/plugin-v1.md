# Plugin Protocol — Frozen v1

**Frozen v1** following Wave 1–6 implementation verification. Provider-scoped `auth:<provider>` grants authorize `auth.request` only for that provider; `details.<section>` targets a known theme section.

## 1. Manifest (`plugins/<slug>/plugin.toml`)
The [current bundle](../../README.md#how-it-works) contains **26 packages** (23 Lua, 3 TrustedWorkers), split into 13 stores, 2 public sources and 11 optional plugins. Defaults v8 retires Extra Metadata and Simple Game Import without removing installed copies, opt-outs, files, plugin KV or game source identities. Missing packages are not registered or granted permissions. Every plugin lives in its own self-contained package under `/plugins/<slug>/` with zero imports of Core internals or sibling plugins. Auto-discovered via `plugin.toml`.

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
Plugins declare input fields on their settings cards:

```toml
[[settings]]
key = "api_key"
label = "Clave de GG.deals"
kind = "secret"            # "secret" | "text" | "file" | "folder"
provider = "gg-deals"      # the rest only for what the app adds to requests
hosts = ["api.gg.deals"]   # each one also in `network`
send = "query:key"         # "query:NAME" | "header:NAME" | "bearer" | "twitch"
```

- A `secret` always has `provider`, `hosts` and `send`, and `auth:<provider>` among its capabilities. It is sealed for the current Windows user and the plugin never receives it. The card shows only whether there is one, and allows replacement or removal. Where there is no such sealing, it is not stored at all. It has at least 4 characters. It is tied to the `provider`, `hosts` and `send` it was typed for: if an update of the plugin changes them, the user is asked for it again.
- A `text` may have them too, when a provider wants a value that is not secret, such as a user name. It is stored and shown as entered.
- **What the plugin gets:** `initialize` carries `{"protocol":1,"settings":{...}}` with the values of its fields that are not secret, by their `key`; an empty field is left out, and a plugin without fields gets an empty object. In Lua it is the parameter of the optional function `initialize`. When the user changes a field, the plugin is asked again what it shows.
- `file` and `folder` are paths that exist when saved.
- `send = "twitch"` is for a `client_id` (`text`) and a `client_secret` (`secret`) with which the app itself gets a token. The token stays in memory. The request carries it with `Client-ID`; if Twitch does not accept the supplied values the plugin gets the status 401.
- Several fields with the same `provider` are all added by its one handle.

## 2. Execution & Trust Classes
- **`lua` (23 bundled plugins):** Runs out-of-process via `playcaddy.exe --plugin-host`, spawned on demand and terminated after idle timeout (`0` idle processes). Restricted Lua environment (no raw `io`, `os`, FFI, sockets, or shell) + host-enforced capability broker + Windows Job Object + headless/hidden desktop containment.
- **`trusted-worker` (3 explicit external workers: `xbox-library`, `ludusavi`, `sunshine`):** Same JSON-RPC 2.0/stdio contract, explicitly labeled **"full access / trusted"** (Job Object provides cleanup/resource bounds, never mislabeled as a security sandbox).

## 3. Wire Protocol (JSON-RPC 2.0 over stdio)
- UTF-8 NDJSON (one message per line). `stdout` reserved for RPC; `stderr` for structured logs.
- Version handshake, correlation IDs, deadlines, cancellation (`cancel`), bounded payload sizes, idempotency keys on writes, and broker-issued handles for large media (never base64 blobs).
- **Host → Plugin:** `initialize`, `library.sync`, `metadata.resolve`, optional `metadata.resolve_batch`, optional `media.search`, `action.invoke`, `job.run`, `ui.resolve`, `shutdown`.
- **Plugin → Host:** `games.query`, `games.propose`, `collections.update`, `sessions.query`, `achievements.upsert`, `hltb.upsert`, `duplicates.propose`, `media.import`, `media.transform`, `http.request`, `auth.request`, `fs.read`, `fs.write`, `tool.run`, `kv.get`, `kv.set`, `jobs.enqueue`, `jobs.progress`, `ui.publish`, `launch.request`.

### What a plugin is asked
- Before anything else `initialize`, with `protocol` and `settings`.
- Every other request is one JSON object. It carries `now_s` and `generated_at` (the time, because Lua has no clock), `request_id`, `job_id` and `kind`.
- `action.invoke`: `action_id` and, when invoked for a game, `game_id`. With the permission `games.read` also `game`, the row `games.query` gives for it.
- `library.sync` and `metadata.resolve`: the same, without an action.
- `job.run`: a job the plugin queued itself. `kind` is its own name for it and `payload` what it stored.
- `ui.resolve`: `slot` and, for the slots about a game, `game_id` and `game` in the same way. It is asked when the user stops on a game, opens its menu or opens the plugin's card in the settings (`settings.<plugin>`, without a game), and again after a job of the plugin ends or the library changes. An action it offers is one of `actions` in the manifest, or one of them with something added after a dot (`duplicates.switch_copy.launch.9`). The answer is `{"slot","component","payload"}` or `null` for nothing to show; `more` may add up to three pieces, each a `{"component","payload"}`, that the manifest declares for the same slot. The plugin of a store (its `id` ends in `-library` and it has `games.propose`) is asked only about games that come from it. Only `games.query`, `sessions.query` and `kv.get` are answered meanwhile: to show something is only to look.
- The answer to work is any JSON. `{"ok":false,"error":"..."}` is a failed job, and `error` is shown to the user.
- `{"ok":false,"retry_after_s":N}` asks for later: the job goes back to the queue for N seconds (1 to 3600; anything else is cut to that) and loses none of its attempts. The plugin's other background jobs wait with it, but not user-initiated actions, also after PlayCaddy is closed and opened; other plugins go on. The user reads one line for the plugin, "MobyGames pide esperar 40 s". A job put off for 24 hours fails.

### Optional protocol-1 addendum: artwork search

**Host → Plugin** `media.search` (Lua `media_search(raw)`) is opt-in. List supported roles under `[activation].events` as `media.search_requested.cover`, `media.search_requested.background`, `media.search_requested.logo` or `media.search_requested.icon`. Only enabled providers with the existing `games.read`, `net:https` and `media.import` grants qualify. No new capability or protocol bump. Do not emulate search with a write-capable job.

Request additions to the usual job envelope and matched `game`, then a sample result (one role per request):

```json
{"game_id":42,"roles":["cover"],"limit_per_role":18,"targets":{"cover":["3:4","2:3"]}}
{"ok":true,"candidates":[{"role":"cover","asset_id":"73","url":"https://cdn.example/73.png","width":600,"height":900,"nsfw":false,"humor":false,"epilepsy":false,"animated":false,"thumb_url":"https://cdn.example/s.png","mime":"image/png","style":"official","score":21}]}
```

- **Read only**, including raw calls. Allow only brokered HTTP for lookup and noninteractive scoped auth, with host-managed pacing. No `media.import`, `games.propose`, KV writes, scheduling, launch, file access or other mutations. Only Core may apply a choice later. Reserve this method against `jobs.enqueue`.
- Result ≤128 KiB UTF-8; ≤18 candidates per role before filtering and after merging sources. No extra, duplicate or null fields. Require the requested role, stable `asset_id` (1–128 ASCII letters/digits or `._-`) and original `url`. The manifest supplies identity; optional `source` must agree.
- Supply `width` and `height` together as positive integers, or omit both if unknown until download. Core validates the decoded original before saving and checks any advertised dimensions against it.
- Only return vetted stills. The optional boolean flags `nsfw`, `humor`, `epilepsy` and `animated` each default to `false`; any `true` excludes that candidate.
- **Optional `query`** in the request: the words the user typed in place of the title, or the name of the game they confirmed. One line, 1–256 bytes of UTF-8, no control characters. Search by it instead of `game.name`, and ignore what else identifies the game (`sources`, `links`, ids). It is absent when it would equal the title. `caddy.media_search` already hands the plugin a `game` with only `id`, this `name` and `platforms`.
- **Optional `reason`, `message` and `suggestions`** in an `ok:true` reply that has no sure match. Plugins that omit them keep working:

```json
{"ok":true,"candidates":[],"reason":"no_match","message":"Steam no tiene ningún juego que se llame exactamente así","suggestions":[{"name":"The Elder Scrolls V: Skyrim Special Edition","url":"https://store.steampowered.com/app/489830","year":2016}]}
```

  - `reason`: a short code such as `no_match` or `ambiguous` (≤128 ASCII letters/digits or `._-`). `message`: one sentence for the user (≤1024 bytes, no control characters).
  - `suggestions`: at most 5 near games, each only `name` (1–256 bytes), `url` and optional `year` (0–9999; 0 or absent is unknown). `url` is the provider's public page of that game, under the same URL rules as pictures but on any public host: Core never fetches it. An invalid field or an extra key rejects the whole reply.
  - Never pick one yourself. The user chooses by a volatile token. Core then adds `url` to the game's links, in place of a link to another game in the same folder of that site, and asks that provider again without `query`, with only that link in `game.links`: it must settle the game without comparing titles. Providers that had no pictures are asked with the confirmed name as `query`.
- In `caddy.media_search`, a normal `caddy.skip` returns an `ok:true` reply with no candidates, its `reason` and `message`, and the near games as `suggestions`, not a skipped job. Failures still return `ok:false`, with `retry_after_s` when applicable.
- Optional: `thumb_url`, `mime` (`image/png`, `image/jpeg`, `image/webp`), `style` (`official`, `alternate`, `white`, `white_logo`, `clean`, `original`, `custom`) and signed integer `score` (provider-local). Omit unknown optional fields.
- **URL handles only**: public HTTPS CDN paths (≤2048 bytes each; ASCII letters/digits, `._~-/` and `%20` for spaces), no userinfo, query or fragment. Never include keys, headers, local paths, binary or base64. Recheck both hosts and every redirect against `network` at fetch time; download without credentials. Core verifies original bytes and issues volatile selection tokens, not URL-based commands.

### Optional protocol-1 addendum: batched metadata resolution (`metadata.resolve_batch`)

**Host → Plugin** `metadata.resolve_batch` (Lua `metadata_resolve_batch(raw)`) is opt-in. Declare `"metadata.resolve_batch_requested"` under `[activation].events` alongside existing `games.read` and `net:https` grants (no new capability, no protocol bump, and zero private hooks or privileges by plugin slug). Plugins that do not declare this event continue to run via individual v1 `metadata.resolve` strictly in field-priority order, and Core automatically falls back to individual v1 `metadata.resolve` in priority order whenever a provider does not support batching or a batch call is unsupported.

Request envelope (closed `game_id` allowlist enforced by host per SP-08; `1..=25` games per batch, carrying `batch_id`, `generation`, and explicit per-batch `idempotency_key`):

```json
{"job_id":42,"request_id":"batch-42","now_s":1798625000,"kind":"metadata.resolve_batch","batch_id":"refresh-99","generation":1,"idempotency_key":"refresh-99/igdb-metadata/0","fields":["description","release_date","genres"],"roles":["cover","background"],"games":[{"id":7,"name":"Portal 2","external_ids":{"steam":"620"},"links":[]}]}
```

Sample result (candidates and partial errors **per game**, deterministic and idempotent):

```json
{"ok":true,"batch_id":"refresh-99","generation":1,"results":[{"game_id":7,"status":"ok","external_ids":{"igdb":"72"},"facts":{"description":"...","release_date":"2011-04-18","genres":["Puzzle"]},"pictures":{"cover":"https://images.igdb.com/.../co1rs4.jpg"}},{"game_id":8,"status":"skip","reason":"no_match"},{"game_id":9,"status":"error","error":"timeout","retry_after_s":5}]}
```

- **Read-only candidate resolution (M1/M6):** during `metadata.resolve_batch`, the plugin may call only `http.request`, passive `auth.request` (`interactive:false`), `games.query`, `kv.get`, and `jobs.progress`. All mutating calls (`games.propose`, `media.import`, `kv.set`, `jobs.enqueue`, `launch.request`, `fs.write`) are refused (`not_now` / `permission_denied`). Core alone arbitrates winning fields and image URLs by configured priority order (respecting manual edits — including manually cleared fields — and reversible locks), discards late results on cancellation or generation change, downloads only winning image URLs, and commits validated writes in bounded SQLite transactions (SP-13).
- **Closed allowlist & partial outcomes:** Core ignores or refuses any result whose `game_id` is not in the batch's closed allowlist. Each item reports `status` (`"ok"`, `"skip"`, or `"error"`). A provider-wide rate limit may return top-level `{"ok":false,"retry_after_s":N}` or per-game `retry_after_s`; partial errors affect only those games and never poison successful siblings.
- **Bounded payload & step budgets:** batch size is capped (`1..=25` games) so provider requests stay within existing host bounds (`http.request` POST body ≤ 8 KiB, HTTP response ≤ 900 KiB, JSON-RPC line ≤ 1 MiB, reply ≤ 512 KiB UTF-8, and 10 million Lua steps per call). `metadata.resolve_batch` is reserved against `jobs.enqueue`.
- **Image handles:** picture URLs in `pictures` (`cover`, `background`, `logo`, `icon`) must be public HTTPS URLs allowed by the plugin's `network` manifest (re-validated at fetch time, downloaded without credentials, never base64/binary). Core chooses the winning image per role by priority **before** downloading bytes.

### What the app answers
| Method | Answer |
| --- | --- |
| `games.query` | `{"games":[...],"has_more","total","revision"}`, in `id` order. Asks: `game_id`, `game_ids`, `store_game_id`, `after_id`, `offset`, `limit`, `fields`, `include_hidden`, `hide_secondary_duplicates`, `include_duplicates`, `include_media`, `include_links`, `in_lists`. A page ends early, with `has_more`, before it passes 900 KB. A row leaves out what is unknown. `sources` lists each store once, under the library plugin's own id; `source_names` has the words Playnite used for it, such as `Xbox Game Pass`. `lists` has the lists that came from Playnite's Listicles with this game in them, `[{"name","place"}]`; with `in_lists` only the games that are in one. |
| `sessions.query` `{"year"}` | `{"sessions":[{"game_id","year","month","duration_s"}],"has_more":false}`. Without `year`, those of every year. |
| `kv.get` | `{"value":...}`, `null` when nothing is stored |
| Every write | `{"ok":true,"accepted":true}`, only after its commit. `games.propose` adds `game_id`, or `game_ids` for a list. `kv.set` adds `stored`. A `null` value deletes the key. |
| `achievements.upsert` | Existing progress is preserved. One that is unlocked stays unlocked, with the `unlocked_at` it had; a date only fills a gap. A field that is absent, `null` or empty keeps the stored value (`name`, `description`, `unlocked_icon`, `locked_icon`, `hidden`, `rarity_percent`), and so does an achievement that the list leaves out. |
| `collections.update` | A list of the plugin's own, shown under "Lista" alongside user lists: `key`, `name` and `game_ids`, up to 10,000. It is replaced whole each time, and goes away without games. It cannot name a user-owned list. |
| `duplicates.propose` | A group with 2 to 256 copies, one of them shown. With an empty `member_game_ids` it dissolves the group that this plugin made under that `group_key`, and every copy is shown again; a key it does not know, or of someone else, is a success that does nothing. |
| `jobs.enqueue` | `{"ok":true,"accepted":true,"queued":true,"job_id"}`. At most 200 wait for one plugin. |
| `http.request` | `{"status_code","body"}`, whatever the status. `body` is text, or a list of bytes when it is not UTF-8. `retry_after_ms` and `headers` (`retry-after`, `x-rl-*`) only when the server sent them; cookies never. Asks: `url`, `method` (`GET` or `POST`), `body` (text up to 8 KB, only for `POST`), `auth_handle`, `headers` (`Accept`, `Authorization`; the second not together with a handle), `timeout_ms` (1 to 10 seconds), `max_response_bytes` (at most 900,000). |
| `jobs.progress` | `{"ok":true,"accepted":true}`. Asks: `current`, `total` or `percent`, and `message`, the text displayed in Actividad. The fallback is `status`. |
| `media.import` | `{"ok":true,"accepted":true,"imported":true,"media_id"}`, or `"kept":true` when the existing picture is retained; then nothing is downloaded. Asks: `game_id`, `role`, `idempotency_key` and either `url`, or `scope` and `path` for a file in the plugin's own folder (it needs `fs.read:<scope>`; the same limits of size and kind). |
| `fs.read` | See "Files". |
| `fs.write` | `{"ok":true,"accepted":true}`, and `handle` after each page but the last. See "Files". |
| `launch.request` | `{"ok":true,"accepted":true}`. Asks: `game_id`, or `"action_type":"url"` with `path`, an address of a known store. With both, playtime counts for that game. Only for a user action (`not_now` otherwise), and once for each job; `busy` during gameplay. |
| `auth.request` | `{"ok":true,"handle":"..."}`, or `{"ok":false,"missing":true}` when a field of that provider is empty. Asks: `provider`, `"interactive":false`; `kind` is optional. A provider without fields in the manifest, and `flow = "system_browser"` until the stores' own sign-in exists, answer `unsupported`. If the plugin asked to sign in (`flow`, or `"interactive":true`) and the job then fails, the user reads that signing in there is not possible yet; with `"interactive":false` the user reads the plugin's own sentence. |

- **Handles:** a handle is a word that means something only for that plugin and in that job. `http.request` with it in `auth_handle` gets the stored values added by the app, after checking the host against their `hosts`. The address must not have a parameter with the same name already. Never after a redirect to another host. They are in no log, error, reply or stored job, and a reply that repeats a secret has it blanked (`***`); values that are not secret are not blanked. If a job fails after `"missing":true`, the user reads the app's own sentence, which names the field and where to fill it in, and the job is not tried again.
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
| `not_now` | Not while the plugin is asked what it shows, nor `launch.request` without a user action |
| `cancelled` | The user cancelled the job or turned the plugin off |
| `failed` | The app could not do it |

- One write is one transaction. The same `idempotency_key` again from the same job gets the first answer and changes nothing.
- **Manual edits win.** A manually edited field is never changed by a plugin, even when intentionally left empty. A plugin fills empty fields and updates the ones it filled itself. What came from Playnite or another plugin changes only through an explicit user action.
- **One copy of a group is always shown**, unless the user hid them all. When the shown one is removed or hidden, another takes its place: first one that is installed, then the oldest in the library.
- **Which game a store means:** the same store and the same id. The title only joins two forms of id of one store (`id_form` in `core/db/plugin_writes.blood` lists them): an imported `CONSOLE_…` and a package family, a list of trophies and a game. A game that already has another id of the same form is another game.
- A game the user removed is not added again by a sync. When a title fits several imported copies in this way, nothing is added either. Both are answered without a `game_id`.
- **What a proposed game opens:** an `actions` entry of type `url` opens an address of a known store (`steam:`, `com.epicgames.launcher:` and the others the app itself can start). One of type `file` opens a program on the local PC and needs the permission `launch.propose`.
- Without `launch.propose`, a `url` entry has to start a game of the plugin's own store, and name an id of that same proposal. Any other makes the whole proposal `invalid_params`.
- `install_directory` is a full path with its drive letter. A network path, `\\?\`, `..` and anything inside PlayCaddy's own folders are left out, and the rest of the proposal counts.
- A proposal may carry several ids of the same copy: all are kept, except those of a copy the user removed or of another game.
- `jobs.enqueue` refuses the kinds that the app uses itself, and any that starts with `note.`.
- A `media.import` sent again under the same key leaves no second file and shows nothing new.
- **The number of a game (`id`) is never used again**, also after the user removes it. A write about a game that is no longer there is `not_found`.
- Dates in seconds count from 1950 to 2100; any other is left out.
- A write that arrives after the user cancelled the job or turned the plugin off is refused and changes nothing.

### Files
A plugin names a word, its `scope`, and never a folder on the local PC. It needs `fs.read:<scope>` or `fs.write:<scope>`. Links are never followed, and nothing outside these places can be named.

| Scope | What it reads | Asks and answer |
| --- | --- | --- |
| `epic` | `*.item` in Epic's manifests and `LauncherInstalled.dat` | no `op`: `{"files":[{"path","content"}],"has_more","unreadable"}` |
| `gog` | `goggame-*.info` in the folder of each installed game | the same |
| `ea` | `__Installer/installerdata.xml` of each installed game | the same |
| `steam` | `libraryfolders.vdf` and `appmanifest_<number>.acf` in each library of Steam | `op` and `path`. A path that starts with `steamapps\` is in Steam's own folder; the answer has the full `path` |
| `amazon`, `itch` | installed title JSON, or a read-only projection of the known local install database as `installed.json` (`id`, `title`, `path`); no account columns, caller SQL or database bytes | same envelope as `epic` |
| `riot` | `RiotClientInstalls.json`, product settings YAML in the Metadata folders | same envelope as `epic` |
| `rockstar` | `titles.dat`, launcher config and install manifests in registered folders | same envelope as `epic` |
| `oculus` | `*.json` and `*.json.mini` under registered library Manifests | same envelope as `epic` |
| `battlenet`, `ubisoft` | nothing: their files are not text | `unsupported` |
| any other word | the plugin's own folder, which the user opens from its card | `op` and `path`, from that folder; up to 8 folders deep |

- The five optional scopes above also require the matching `<scope>-library` package. No `path` or `op` is accepted; `patterns` never widens the host allowlist. Source identity and exclusions use `amazon`, `riot`, `rockstar`, `itch`, `oculus` even for package-suffixed IDs or known Playnite GUIDs. These names do not identify a different copy.
- Other places are open to any plugin with the permission; they are only for reading, except the plugin's own folder.
- `"op":"read_file"`: `{"path","content"}`. `"op":"list_dir"`: `{"exists","entries":[{"name","is_dir","size","modified"}]}`. A folder that is not there has `"exists":false`.
- A file is UTF-8 text of up to 256 KB. All the files of a store together are up to 700 KB; `has_more` says that some did not fit, and `unreadable` how many could not be read. `library.plugin` brings the rest and then ends the job saying that a game may be missing.
- `fs.write` asks `path` (one name ending in `json`, `csv`, `md`, `txt` or `xml`; letters without accents, digits, `.`, `-` and `_`) and `content`. Whoever reads the file finds the old one or the new one, never half. Up to 2,000 files.
- **A long file in pages:** each page has `row_offset` (its first row) and `final`. The first has `row_offset` 0 and no `handle`; the others repeat the `handle` of its answer. The pages are joined in the order of their rows when the one with `"final":true` arrives, and until then the old file stays. Up to 1,000 pages and 64 MB. A new first page forgets what was half done.
- `flow.json` is written only by the app. A plugin that writes one leaves it in its own folder, where Flow Launcher does not look.
- After the import nothing is read from Playnite.

### What it is told
A plugin that names one of these in `events`, and is on, is told by itself:

| Event | What it gets |
| --- | --- |
| `game.started` | `job.run` with `kind` and `event` = `game.started`, and `game_id` (with `games.read` also `game`) |
| `game.session_ended` | the same, with `duration_s` in seconds and `session_id`, the native session’s stable, opaque sync ID |
| `library.sync_requested` | `library.sync`: once a day, not before one minute after opening the app and never during gameplay |

- The first two arrive also during gameplay, so they must be short. These are not user actions. An ordinary notification can be redelivered after a crash. Deduplicate by `session_id`, never duration, game or job attempt. Core claims a session before invoking end hooks: at most once, not guaranteed delivery. `game.started` is not told late.
- The start and end of a game of a store are seen by the program that runs in the folder of the game. A game without a known folder has no time and tells nothing.

### Ludusavi actions (optional v1 extension)

- Only an enabled, consented worker declaring `game.session_ended` receives automatic backup work. Core requests `action.invoke` with `action_id: "ludusavi.backup"` if declared, otherwise `job.run` with `kind: "game.session_ended"`. Both carry `event`, `game_id`, `duration_s`, `session_id`. Never send both. The worker must also persist a receipt by `session_id` **before** invoking the backup CLI. No replay or automatic job may restore.
- Restore is a separate explicit user journey. The worker must declare both `ludusavi.restore.preview` and `ludusavi.restore.confirm`. Preview receives `game_id` and `snapshot_id` and returns `{"ok":true,"preview":{"game_id":7,"snapshot_id":"snapshot-3","token":"opaque-version","changes":["save.dat"]}}`. No writes. The token must bind both the selected snapshot and the live save state.
- Only explicit confirmation of that exact preview can queue `action.invoke` for `ludusavi.restore.confirm` with `game_id`, `snapshot_id`, `token`. The host checks the idle state at request and dispatch, expires the preview after 120 seconds and invalidates it on launch, replacement, consumption or restart. The worker must recheck that the game is stopped and the snapshot and live state still match immediately before writing. Unknown, changed, expired or reused: refuse and request a new preview. Never substitute the newest copy. Generic invocation and plugin scheduling cannot issue confirmation.

### How long it lives
Concurrency is bounded by the configured refresh lanes plus a reserved slot for user-initiated actions (defaulting to a RAM-safe budget of 2 background Lua workers + 1 interactive slot, scalable only within the aggregate 120 MiB working-set budget). **User actions for one plugin run one at a time, in submission order**, so an action may read a value, change it and store it. One that waits to be tried again does not hold back the next. Actions of different plugins run side by side, and so may an action and a background job of the same plugin. A job has 180 seconds (excluding host-managed rate-limit queue wait time), `ui.resolve` has 10, and a call has 10 million Lua steps, so longer work is a chain of jobs. While a game runs, everything but user actions waits.
- During a metadata refresh batch, the host may keep a small warm pool of `--plugin-host` processes isolated strictly per `plugin_id` (under Job Object + hidden desktop containment). Each job executes inside a **fresh Lua VM** created for that job so zero Lua globals, handles, or permissions leak between jobs. Warm workers are recycled immediately when plugin settings, keys, permissions, or package files change, and every idle worker receives `shutdown` (and is terminated after one second) when the batch ends (`0` idle processes).
- Cancelling, turning the plugin off or closing the app ends active children at once; closing gives unfinished background jobs back to the queue.
- A request to the web that a plugin makes in the 250 ms after the user cancels may still leave: that is how often the app looks.
- A retried user action goes before the newer ones that wait.

A plugin with `library.sync_requested` in `events` gets the button "Actualizar la biblioteca" on its card, made by the app, so it needs none of its own. It queues one `library.sync`; while that waits or runs, another press queues nothing. No `library.sync` runs during gameplay, whoever asked for it: it waits, the button and the card say so, and one that was going on stops until the game ends.

## 4. Declarative UI & Anti-Focus-Theft Invariant
- Slots: `home.sections`, `sidebar.items`, `details.<section>`, `game.context_actions`, `game.badges`, `search.filters`, `settings.<plugin>`, `activity.entries`, `fullscreen.home`, `fullscreen.game`. On the page of a game, `game.badges` and `details.<section>` are drawn at the end, one group for each plugin with its badges first; a plugin that answers late goes after those already shown.
- Components: `text`, `metadata-rows`, `badges`, `list`, `cards`, `gallery`, `progress`, `duration-summary`, `table`, `actions`.
- `game.context_actions` is only for what is about that game. What works on the whole library is a button on the card (`settings.<plugin>`).
- `actions` is `{"actions":[{"id","label","on"}]}`. `on` only for an option that is on or off now: it is drawn with a tick, and in the menu of a game the user can press several. In that menu a plugin with one entry has a line of its own, and one with several opens them under its name. Keep a label under 40 letters. When an action ends, its `message` or its `error` is shown to the user after the name of the plugin, in one line.
- **Hard ban:** No plugin-created windows, no modal dialogs, no HTML injection, no executable UI callbacks, and **no private APIs for first-party plugins**.

## 5. The kit: `caddy`
Before a Lua plugin's own source, the app loads one table, `caddy`, into its Lua. It is part of the app (`core/plugins/kit.blood`), so a plugin copies nothing and asks for nothing. It is there to save work and gives no extra power: everything in it goes through `host_call`, with the same permissions as a call the plugin writes itself. It cannot be changed; trying to is an error.

This is a whole plugin. It asks a web page about a game when the user presses a button and keeps the answer:

```lua
caddy.service('Ejemplo') -- the provider's name, for user-facing messages

local function look(request)
    local game = caddy.game(request)
    local address = 'https://api.example.org/players?title=' .. caddy.url_encode(game.name)
    local body = caddy.fetch({ url = address }, { players = true }) or caddy.stop('Ejemplo no conoce este juego')
    caddy.store('players', body.players)
    return caddy.finish(game, 'Ejemplo: ' .. caddy.thousands(body.players) .. ' jugadores')
end

function action_invoke(raw) return caddy.answer(raw, look) end
function ui_resolve(raw)
    return caddy.show(raw, { ['game.context_actions'] = function() return caddy.button('example.look', 'Mirar cuánta gente juega') end })
end
```

Its `plugin.toml` asks for `games.read`, `net:https`, `kv.own`, `jobs.schedule` and `ui.contribute` and names `api.example.org` in `network`. A plugin defines only the functions it needs: `action_invoke`, `job_run`, `metadata_resolve`, `media_search`, `library_sync`, `ui_resolve`. Each takes one line of JSON and returns one.

**When the app refuses.** `host_call` raises one word: `permission_denied`, `host_not_allowed`, `invalid_params`, `not_found`, `unsupported`, `too_large`, `bad_media`, `rate_limited`, `server_error`, `offline`, `busy`, `not_now`, `cancelled` or `failed`. The functions below either return `nil` and that word, or **end the request**: the work stops there and the user reads a sentence in Spanish. Each one says which.

**What it costs.** Loading the kit costs a call nothing. Reading a full page of 900 KB of `games.query` takes about two thirds of the steps of a call, so ask for the `fields` you need.

### Requests and answers
| Function | What it does |
| --- | --- |
| `caddy.service(name, seconds)` | Sets the name that the kit's sentences use and the seconds the provider wants between two requests. Once, at the top. Write next to it where that limit is published. |
| `caddy.answer(raw, work)` | Reads the request, calls `work(request)` and returns what it answers as JSON. Whatever ends the request becomes `{"ok":false,"error":"..."}`, with the app's word in `detail` and `retry_after_s` when all it takes is to wait. |
| `caddy.show(raw, slots)` | For `ui_resolve`. `slots` has one function for each slot; it takes the game and returns a component and its payload, or nothing. To show several things in one place it returns them one after another: `return 'metadata-rows', { rows = rows }, caddy.button('example.again', 'Contar otra vez')`. An error inside shows nothing. |
| `caddy.button(id, label)` | A component and its payload: one button that calls `action_invoke` with that `action_id`. |
| `caddy.stop(sentence, word)` | Ends the request with that sentence. Never returns. |
| `caddy.explain(word, otherwise)` | The sentence for the user about a refusal: what happened and what the user can do. `otherwise` is used when the word is `failed` or missing. |
| `caddy.finish(game, line)` | Counts the game (`nil` counts nothing), writes `line` in the activity list and returns the answer of a request that went well. |
| `caddy.totals()` | A component and its payload with the date of the last request and how many games were asked about. For `settings.<plugin>`. |
| `caddy.now()` | The time of the request in seconds since 1970. |

### Talking to the app and the web
| Function | What it does |
| --- | --- |
| `caddy.call(method, params)` | Any method of section 3. Returns the answer, or `nil` and the word. `params` may be text that is JSON already. |
| `caddy.write(method, params)` | The same for a write. It adds the `idempotency_key`, so the same write twice in a job happens once. Returns the answer when it says `ok`, else `nil` and the word. |
| `caddy.load(key)` | What the plugin stored under `key`; `nil` when there is nothing, `nil` and the word when the app refuses. |
| `caddy.store(key, value)` | Stores it; `nil` deletes it. A refusal ends the request. |
| `caddy.remember(game, name, value)` | Stores something about a game, under its number. A refusal ends the request. |
| `caddy.recall(game, name)` | What was remembered; `nil` when there is nothing, `nil` and the word when the app refuses. |
| `caddy.key(provider)` | The handle for the key the user gave for that provider, for `auth_handle` below. Without a key the request ends and the user is told where to put it. |
| `caddy.fetch(request, keep)` | `http.request`, with 10 seconds and 900,000 bytes unless `request` says otherwise. With `keep`, a table such as `{ name = true }`, the reply is read as JSON and only members with those names are kept, at any depth: much cheaper on a large reply. What is skipped is not checked, so a reply that is broken only there is read all the same; of two members with one name the last one counts. Without it the body comes as text. A 404 is `nil`; no answer, another status or a reply that is not JSON ends the request. It keeps the pace given to `caddy.service`: the requests of one job go together and the next job waits for all of them. After a 429 nothing is asked until the time the server gave, or a minute, or its own pace if that is longer. Either wait ends the request with `retry_after_s`. |

### Games
| Function | What it does |
| --- | --- |
| `caddy.game(request)` | The game of a request or of a queued job. Without one, the request ends. |
| `caddy.find_game(id, fields)` | The game as it is now, or `nil` and the word. `fields` is optional. |
| `caddy.page(query)` | One page of `games.query`. Returns its games, the `after_id` of the next page or `nil` when this was the last, and the `total`. A refusal ends the request. |
| `caddy.games(ids, query)` | The games with these ids, by their id. `query` has the `fields` and the rest. What is not there any more, or cannot be read, is left out. |
| `caddy.store_id(game, plugin)` | Its number in the store of that library plugin, as text, or `nil`. |
| `caddy.linked(game, pattern)` | What `pattern` captures in the game's links, or `nil` when none fits or two different ones do. |

### Values and text
| Function | What it does |
| --- | --- |
| `caddy.decode(text, keep)` | Reads JSON up to 32 levels deep. Returns the value, or `nil` and why it could not. A `null` member is left out; inside a list it is `caddy.null`. `keep` works as in `fetch`. |
| `caddy.encode(value)` | Writes JSON on one line, with the names in order. A number that JSON cannot hold is an error. |
| `caddy.list(items)` | Marks a table as a list, so that an empty one is written `[]` and not `{}`. |
| `caddy.is_list(value)`, `caddy.is_object(value)` | Whether a value that was read from JSON is a list, or an object. |
| `caddy.null` | Writes `null`. |
| `caddy.url_encode(text)`, `caddy.utf8(code)`, `caddy.unaccent(text)` | Text for an address, the character with that number, and text with its Latin accents taken off. |
| `caddy.thousands(n)`, `caddy.day(when)` | `1.234.567` and `28/12/2026`. `when` is in seconds, or a time such as `generated_at`. |
| `caddy.plain(text)` | A name as it may be shown: without control characters, marks of HTML or addresses that run something. |

### Work that is too long for one job: `caddy.chain`
A call has 10 million steps and a job 180 seconds, so work on the whole library is done in pieces, one job after another. `caddy.chain` remembers how far it got. When the app closes, or a job fails, that piece is done again and the work ends the same. The user keeps seeing the last result until the new one is whole. This is all of a plugin that lists the games the user has finished:

```lua
local KIND = 'Repasar los juegos terminados' -- what the activity list says while it works

-- One piece: a page of the library. `state` is whatever the piece before it left.
local function look(state)
    local games, after = caddy.page({ after_id = state.after, limit = 1000, fields = { 'name', 'completed' } })
    local names = caddy.list()
    for _, game in ipairs(games) do
        if game.completed then names[#names + 1] = game.name end
    end
    state.pages, state.count = state.pages + 1, state.count + #names
    caddy.chain.put({ ['page:' .. state.pages] = names }, true)
    if after then
        state.after = after
        return caddy.chain.next(state)
    end
    return caddy.chain.publish({ count = state.count })
end

local function start() return caddy.chain.start(KIND, { after = 0, pages = 0, count = 0 }) end
function action_invoke(raw) return caddy.answer(raw, start) end
function job_run(raw) return caddy.answer(raw, function(request) return caddy.chain.run(request, look) end) end

local function settings()
    local summary, get = caddy.chain.live()
    if not summary then return 'metadata-rows', { rows = { { label = 'Terminados', value = 'Sin contar' } } } end
    return 'metadata-rows', { rows = {
        { label = 'Terminados', value = caddy.thousands(summary.count) },
        { label = 'Los primeros', value = table.concat(get('page:1') or {}, ', ') },
    } }
end
function ui_resolve(raw) return caddy.show(raw, { ['settings.example'] = settings }) end
```

It needs `games.read`, `kv.own` and `jobs.schedule`. `start` belongs in the action or in `library_sync`, `live` where something is shown, and the rest in the function given to `run`. Whatever the app refuses ends the request, except in `live`.

| Function | What it does |
| --- | --- |
| `start(kind, state)` | Queues a new run and returns the answer of the request. `kind` is what the activity list shows, so write it for the user; `state` is any value that JSON can hold. A run that was half done gives way to the new one. |
| `run(request, step)` | For `job_run`: calls `step(state)` for the piece whose turn it is. `step` ends in `return caddy.chain.next(...)` or `return caddy.chain.publish(...)`. It may be called again for the same piece, so it changes nothing outside the chain that cannot be done twice. |
| `put(values, result)` | Stores values by name, without `|` in it, for the later pieces. With `result` true they are part of the result and stay until the next one. |
| `get(name)` | A value that this run stored. One that is not there ends the request. |
| `key(name)` | The key under which `kv.get` finds it. |
| `next(state)` | Remembers `state` and queues the next piece. |
| `publish(summary)` | Shows this result in place of the last one and removes everything else the chain stored. `summary` is a small value: how many, when. |
| `live()` | The `summary` on show and a function that gives a value of its result by name; `nil` when there is none yet. |

It stores under `work`, `names`, `live` and `<run>/<name>`: a plugin uses other keys for what it keeps by itself. `state` travels in a job and is stored for each piece, so keep it small and `put` what is large.

### Bringing the games of a store: `caddy.library`
Every plugin of a store does the same: it reads what the store's program left on this PC and what the user’s account has, proposes the games, opens one, and shows the same badge and settings. All that is in `caddy.library.plugin`; a plugin writes only what is its own. This is a whole one:

```lua
local library = caddy.library

local shop = {
    plugin = 'example-library', store = 'example', name = 'Ejemplo', launcher = 'el programa de Ejemplo', play = 'Jugar en Ejemplo',
    files = { 'installed/*.json' }, -- only for a store of the table "Files"; leave it out for any other
}

-- The number of a game in the store, or nothing when it is not one.
function shop.id(value)
    if type(value) == 'string' and value:match('^%d+$') then return value end
end

function shop.address(id) return 'steam://rungameid/' .. id end

-- Adds the games of one file to `found`, by their number. True when it understood the file.
function shop.read(file, found)
    local game = caddy.decode(file.content)
    local id = caddy.is_object(game) and shop.id(game.id)
    if not id then return false end
    found[id] = library.installed(game.name, game.folder, game.size)
    return true
end

-- The games of the user’s account by their number, or nothing when the store does not give them.
function shop.games(handle)
    local page = library.fetch('https://api.example.org/games', handle, { games = true, id = true, name = true })
    if not page or not caddy.is_list(page.games) then return nil end
    local found = {}
    for _, game in ipairs(page.games) do
        local id = caddy.is_object(game) and shop.id(game.id)
        if id then found[id] = { name = library.text(game.name) } end
    end
    return found
end

library_sync, action_invoke, ui_resolve = library.plugin(shop)
```

It needs `games.read`, `games.propose`, `kv.own`, `launch.request`, `fs.read:example`, `auth:example-library` and `net:https`, and names the actions `example.sync` and `example.play`. The app has no sign-in for any store yet: `shop.games` is not called until it has, and the user is told so only by the plugin's card. With `events = ["library.sync_requested"]` the app asks it to bring them; one that cannot bring anything yet leaves that out. It proposes no way to open a game, because the app knows how to start those of each store. It stores when it last worked and whether there was an account under `last`. A game that is not in a file or in the account is never reported as gone.

| Name | What it is |
| --- | --- |
| `shop.always` | True when the address opens something also for a game that is not on this PC. |
| `shop.games(handle)` | It may return a second value: the sentence about what is missing from the list. What came is saved and the user reads that sentence. |
| `shop.note` | One more row for the card in the settings, with `label` and `value`. |
| `shop.button(id)` | Instead of the button that opens the game: a component and its payload, or nothing. |
| `shop.actions` | More actions by their name after the dot, each a function of the request. |
| `library.plugin(shop)` | The functions for `library_sync`, `action_invoke` and `ui_resolve`. |
| `library.fetch(url, handle, keep, most)` | One answer of the store with the user’s session: the members in `keep`, as in `caddy.fetch`, and its size. `nil` when it is not a good one or has more than `most` bytes. It ends nothing, so what is on this PC is saved all the same. |
| `library.propose(found)` | Proposes games by their number: how many were sent, and the app's word when it refused some. |
| `library.installed(name, folder, size)` | What `found` has for a game on this PC. |
| `library.account(shop)`, `library.own_id(shop, game)` | The handle of the user’s session, or `nil`; and the number that this store gave to a game. |
| `library.text(value)`, `library.folder(path)`, `library.file_name(path)` | A line of text or `nil`; a whole folder of this PC, with the letter of its drive, or `nil`; and the name of a file in small letters. |

### Completing a game's data: `caddy.metadata`
| Function | What it does |
| --- | --- |
| `title_key(name)` | A title without spaces, accents, capitals or the signs that say nothing, to compare two of them. A `+` stays ("N", "N+" and "N++" are three games) and whatever is between two figures becomes a dot ("1.5" is not "15"), so it is not for an address. |
| `date(text)` | `2011-04-18`, `2011-04` or `2011` from the ways providers write a date, else `nil`. |
| `on_pc(game)` | Whether the game can be one for PC. |
| `search_names(game)` | The original name first, then a single expanded search if the title starts with a known abbreviation (for example `BG3` → `Baldur's Gate 3`). |
| `choose(game, rows, optional)` | Picks one matching row by `name` and, when known, `platforms` and `dates`. A whole title wins over alternatives. Matching accepts 2–5 letter initials of consecutive words, standalone Roman I–XX or digits, and edition suffixes (Standard, Deluxe, Digital Deluxe, Gold, Premium, Ultimate, Complete, Game of the Year). Different or missing numbers, remasters and remakes do not match. Instead of a list, pass a function taking a search name and returning rows to try `search_names` in order until one match is clear. No unique match ends the request, or returns `nil` if `optional` is true. |
| `check_title(game, row, searched)` | Ends the request when `row` is not this game, by the same rule: the title and, when both sides say them, the platform and the year. `row` is as in `choose`; only a name will do when nothing else is known. The sentence blames the link, unless `searched` is true. A plugin asks this about the record it is going to write, not about the one that led to it. A copy that the user owns in that store needs none of this: its number is enough. |
| `complete(game, facts)` | Proposes what a provider knows and returns the answer of the request: what was saved, what was preserved and what could not be done. `facts` can have `description` (a text, or several: the first with something to read is used), `release_date`, `critic_score`, `community_score`, the lists `genres`, `developers`, `publishers`, `features`, `tags` and `series`, `links`, `more_features` (added to the ones it has) and `pictures` (`cover`, `background`, `logo`: addresses). Lists and pictures only fill a gap. |

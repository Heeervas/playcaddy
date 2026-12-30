# Spotted patterns (anti-patterns caught and fixed)

Recurring design, architecture, UX, Windows-shim, and verification anti-patterns caught in real use and cross-family reviews on PlayCaddy. Read before planning, building, or reviewing a PR so we stop paying twice for the same mistakes as the repo grows.

Complements [STATE.md](../STATE.md) (live status & open gaps). Add a new entry whenever a fix exposes a repeatable pattern; keep each entry short, concrete, and linked to its fix commit.

## Start-of-work checklist (read before planning, building or reviewing)

Coordinators copy the applicable rules into every worker brief; builders check them before handoff; reviewers treat violations in the diff as blocking.

- **A. Windows native hit-testing & C shims**
  - **SP-01 Titlebar `HTCAPTION` exclusions follow top-edge layout changes:** whenever any clickable control moves into `y < 36` (rail, toolbar, brand area), update `pc_gui_route_f11` (`ui/app/feedback.c`) `actions[]` rects so clicks hit `HTCLIENT` instead of dragging/maximizing the window. Linux scene tests and offscreen captures never run Win32 `WM_NCHITTEST`.
- **B. Build/test load & `wheelsdown` hygiene**
  - **SP-02 Never run full Blood suites or `blood build --emit ir` across parallel worktrees:** `blood test` (~2.6 GB/group) and dual-target `blood build --emit ir` (~300 MB IR/target) can exhaust host memory when launched concurrently. Parallel builders run only `blood check --frozen`, `blood lint --frozen`, and targeted `scripts/test.sh -k "<words>"`; full `scripts/test.sh` runs serialized inside `wheelsdown.toml`, and Windows release builds offload to the configured Windows build host via `scripts/win-ui.sh build`.
  - **SP-06 Never strip skills with `--no-skills`; keep `.agents/quality.yaml` valid alongside Blood validation:** PlayCaddy ships `.agents/quality.yaml` and `.agents/schemas/quality-policy-v1.schema.json` (`core_source_v1` + `python_ast_v1` + `file_size` report) so `builder-assurance` and all user skills stay enabled on Pi/subagent workers, paired with `.agents/validation.md` (`blood check --frozen`, zero *new* lint findings in touched files, targeted `-k` / serialized `wheelsdown`).
  - **SP-09 Keep tests that call `*_tests.blood` helpers out of production `.blood` files:** put the entire test in a sibling `*_tests.blood` file so release builds exclude the caller and helper together.
  - **SP-10 Never force `--engine vm|native` or cold dual `--emit ir` in the everyday `scripts/test.sh` gate:** in Blood `v0.0.25`, `blood test <pkg>` is transitive, AND passing `--engine vm` or `--engine native` explicitly disables `k2-verdicts` caching (`verdicts.blood:388`). Likewise, `--emit ir` forces cold `--release` shards (`emit_ir.blood:288`, ~300 MB/target). Use ONE shared `--db "$stores/all"` store, omit `--engine` with `BLOOD_TEST_VM=0` + `BLOOD_CC=clang` (automatic native execution + incremental verdict reuse), and use cached `blood build --dev` for whole-program `[access]`/`worker_violation` checks (running Windows `--emit ir` only when Windows shim/host files change).
  - **SP-13 Never nest `raw_connection` and `app.database()` on Windows:** `bsqlite.Database.open_rw_trusted` holds an exclusive handle on Windows; close `raw_connection` before calling helpers that open `app.database()` (see `0837526`).
- **C. Desktop & Fullscreen UX / muscle memory**
  - **SP-11 Keep hover paint-only across the entire scene:** avoid unconditional invalidation, hover reads and state opacity on static screens. See `fb14caf`.
  - **SP-03 No passive `v.decorative()` scrollbars:** every visible scrollbar in a scrollable view (Details list, Dossier, Grid, List) must be genuinely interactive (`v.on_drag` + track click, 12–14 pt hit zone, bypassing `glide_list()` during drag so the thumb tracks the pointer with zero lag).
  - **SP-04 Compose orthogonal filters instead of overloading one mutually exclusive index:** base views/presets (`Todos`, `Instalados`, `Favoritos`, `Recientes`, `Listas`, saved presets) and transient store badges (`Steam`, `Xbox`, `GOG`…) are separate state axes (`BaseView AND StoreBadge`). Clicking a store badge narrows the active view; switching base view resets the transient badge.
  - **SP-05 Never collapse distinct DB fields in UI projections:** when SQLite already holds multiple user-relevant fields (`critic_score`, `community_score`, `user_score`), project all of them into view structs instead of silently dropping two and hardcoding a single fallback.
  - **SP-14 Things that move under a pointer at rest are not the pointer moving:** judge a press by what the last frame showed under the pointer, never by distance, and do not let a layout change dismiss what he opened.
  - **SP-12 Never act on renumbered keys or unloaded data:** "not read yet" is not "read and empty", and a key that a write renumbers is stale from the moment the write is sent, not from its answer.
  - **SP-15 Count games, not store copies:** merge duplicate history before filtering the recommendation pool. A hidden copy can hold the only playtime or completion record.
- **D. Plugin runtime, defaults & write boundaries**
  - **SP-16 Test plugin replies through their Core consumer:** a Lua test can accept a sparse candidate or skipped-job envelope that rejects an entire picker page. Feed real host replies, including misses, into the picker (PR-31, [artwork search tests](../core/app/artwork_search_tests.blood)).
  - **SP-07 Activation policy must match user intent and separate local discovery from cloud auth:** never leave all migrated/local plugins silently disabled behind an empty `[]` default; persist a versioned, reversible first-run activation policy in SQLite that never overwrites explicit user toggles, and never block local installed-game scanning when cloud API keys/login are missing.
  - **SP-08 Enforce write-scope guards at the host boundary, not only inside Lua helpers:** `ImagesOnly`, `MissingOnly`, and manual-edit protection must be enforced in Core (`core/app/runner.blood` + transactional guards in `core/db/plugin_writes.blood`), because plugin calls can bypass helper wrappers.

---

## Detailed entries

### SP-11 · One control can disable fast hover for the whole window
- `Scene.invalidate()` clears `hover_only_paint`. A single `v.hover_within` makes the declaration hover-dependent. Even without a rebuild, any `hover_opacity` or `pressed_opacity` prevents the `fast_hover` shortcut in pinned `pkg/ui/step.blood`.
- **Fix (`fb14caf`):** invalidate for app changes, not toolkit-only paints. Prefer `inherit_hover` with `hover_bg`, `hover_color` or `hover_border` for stable controls, including shared tooltips and scrollbars.

### SP-01 · Top-edge layout move breaks Win32 titlebar hit-testing (`feedback.c`)
- **Bad pattern:** moving the Desktop left rail to start at `y = 0` (`feat/pr1-muscle-memory-scroll`, `a9fe9f5`) put the `Inicio` button at `x = 8..48, y = 12..52`, while `ui/app/feedback.c` still registered `actions[] = {88, 0, 16384, 36}` as the only `HTCLIENT` region. On Windows, the top 24 pt of `Inicio` acted as window caption (dragging or maximizing on click).
- **Why checks missed it:** Linux VM/native scene tests dispatch clicks directly to `ui.Scene`, and offscreen captures only inspect pixels. Caught by Claude Opus cross-family review.
- **Fix (`d0807a6`):** split `actions[]` into `{0, 0, 56, 36}` (rail) and `{144, 0, 16384, 36}` (toolbar controls), leaving only the `56..144` brand gap draggable.

### SP-02 · Parallel full `scripts/test.sh` + unguarded `blood build --emit ir` OOM-crashes Linux host
- **Bad pattern:** launching 3 parallel Astra worktrees that each invoked full `./scripts/test.sh` caused multiple concurrent `blood build --emit ir` (unguarded by `in_place`) + 3 concurrent `blood test` processes (~2.6 GB each) to exhaust RAM and crash the host (2026-12-28).
- **Root cause:** `wheelsdown.toml` only ran `playcaddy-hygiene` (so builders ran the full suite themselves), and `scripts/test.sh` left `blood build --emit ir` outside its `in_place` memory semaphore with a 3-slot cap.
- **Rule:** builders run targeted `blood check --frozen` + `scripts/test.sh -k "<pattern>"` only; `wheelsdown.toml` runs serialized `scripts/test.sh` one branch at a time; `scripts/test.sh` guards `blood build --emit ir` inside `in_place` with a 2-slot cap; Windows release builds offload to the configured Windows build host. See `wheelsdown` skill `references/blood.md`.

### SP-03 · Decorative-only scrollbar indicator (`cinema.blood` `position_mark`)
- **Bad pattern:** `cinema.blood:246-256` drew a 3 px `v.decorative()` rectangle as a scroll position mark without `on_drag` or track clicks, and `dossier.blood` had no draggable thumb at all.
- **Fix (`a9fe9f5`):** reusable interactive scrollbar in `ui/renderer/kit.blood` using `pkg/ui`'s `v.on_drag` + track click, bypassing `glide_list()` during drag.

### SP-04 · Mutually exclusive sidebar index breaks store badge filtering
- **Bad pattern:** `ui/app/library.blood` and `ui/renderer/posters.blood` routed both base views (`Instalados`, `Favoritos`) and top store pills (`Xbox`, `Steam`) through one shared `.Filter(index)`, so clicking `Xbox` inside `Instalados` jumped back to all games.
- **Fix (`a9fe9f5`):** separate `active_store_badge: Option<str>` composed with the active base view/preset inside `DesktopShell.effective_filter()`, resetting on base-view change and preserving on view-mode (`Detalles`/`Cuadrícula`/`Lista`) switch.

### SP-05 · Dropping `community_score` and `user_score` in renderer projections
- **Bad pattern:** SQLite loaded all 3 scores (`critic_score`, `community_score`, `user_score`), but `dossier.blood:50` collapsed critic/community into one ribbon cell and ignored `user_score`, while `ui/app/posters.blood:110-120` only copied `critic_score` into `TableCells`.
- **Rule:** project all 3 scores and drive visibility from shared Settings → Apariencia → Campos visibles (PR-2).

### SP-06 · Stripping `--no-skills` to dodge a missing `.agents/quality.yaml`
- **Bad pattern:** an earlier workaround passed `--no-skills` to Pi workers because PlayCaddy lacked `.agents/quality.yaml` and `builder-assurance` preflight exited `3` (`no .agents/quality.yaml`), silently dropping research, UX, review, and engineering skills along with it.
- **Rule:** never pass `--no-skills` to Pi or subagent workers. Maintain `.agents/quality.yaml` + `.agents/schemas/quality-policy-v1.schema.json` in the repo (`core_source_v1`, `python_ast_v1`, and `file_size` report) alongside Blood's `.agents/validation.md` gates so every worker keeps full skills and deterministic quality checks pass cleanly.

### SP-07 · Empty `enabled_plugins = []` default hiding working local store scanners
- **Bad pattern:** `ui/settings/lib.blood` defaulted `enabled_plugins` to `[]`, which prevented `core/app/plugin_events.blood` from running the already-implemented local store scanners (Steam/Epic/GOG/EA/Xbox) and made the app look disconnected on first launch.
- **Rule:** persist a versioned, reversible first-run activation policy in SQLite (`plugins.defaults_version`), never overwriting explicit user choices, and surface honest per-plugin connection badges (PR-3).

### SP-08 · Host-boundary enforcement for `ImagesOnly` and `MissingOnly` writes
- **Bad pattern:** filtering proposals only in Lua kit helpers leaves `core/app/runner.blood` able to dispatch raw plugin writes, and `core/db/plugin_writes.blood` permits providers to overwrite their own earlier fields even when the user asked for *missing-only* refresh.
- **Rule:** enforce `ImagesOnly` at `core/app/runner.blood` and `MissingOnly` transactionally in `core/db/plugin_writes.blood` (PR-4A).

### SP-09 · Test-only helpers break Blood release builds
- **Bad pattern:** placing an `@test` function (a Blood `test` block) in a production `.blood` file when it calls a helper defined in `*_tests.blood`.
- **Why tests pass:** `blood test` loads both files. `blood build --release` excludes `*_tests.blood` but still resolves names in the production file, so the helper call fails with `unbound_name`.
- **Fix:** move the test, not the helper. `3d2b732` moved the `store_plugin` caller to `core/app/plugin_defaults_tests.blood`; `a8b91b2` moved the `stopped` caller to `core/plugins/kit_tests.blood`.

### SP-10 · Forced `--engine vm` and cold `--emit ir` silently broke incremental speed (434 s → < 40 s)
- **Bad pattern (part 1):** splitting PlayCaddy into 4 package-group `--db` stores re-ran transitive suites 4×.
- **Bad pattern (part 2):** even after unifying into one `--db "$stores/all"` store, `scripts/test.sh` still passed `--engine vm` (which Blood `v0.0.25`'s `verdicts.blood:388` excludes from `k2-verdicts` caching, forcing all 669 tests to re-run in the interpreter for ~360 s) and ran 2× cold release `--emit ir` (~63 s, 600 MB discarded per landing), plus `shell_fixture()` built 400 games before truncating to 4 across 174 GUI tests.
- **Fix:** omit `--engine` with `BLOOD_TEST_VM=0` + `BLOOD_CC=clang` so Blood runs native by default and caches eligible verdicts in `k2-verdicts`; replace unconditional 2× cold `--emit ir` with cached `blood build --frozen --dev playcaddy.gui.main` (gating Windows `--emit ir` to Windows host/shim/UI-bridge diffs); parameterize `art_fixture_with(4)` for `shell_fixture()`.

### SP-13 · Nested `raw_connection` + `app.database()` breaks Windows metadata refresh
- **Bad pattern:** `core/app/runner.blood:claim_job` held `raw_connection(app.root)` open while calling `prepare_refresh` and `start_job`, both of which opened `app.database()` (`bsqlite.Database.open_rw_trusted`). Linux tolerated two handles; Windows rejected the second open, failing every metadata refresh job with `"No se pudo comprobar la actualización"`.
- **Fix (`0837526`):** split DB work into strictly disjoint `next_claim` → `prepare_refresh` / `start_job` → `finish_claim` connection lifetimes.
- **Cross-thread contention:** On Windows retry only `bsqlite.Error.Busy` at file open (stepped sleeps, 2 s budget). Never replay SQL or use retries to mask a same-thread nested open.

### SP-12 · Choices offered from details not yet read, or by numbers a save was changing
- **Bad pattern:** the big screen took missing `Details` for "one way to start" and skipped the chooser. Open menus kept action ordinals while a save was reordering them, so a press could start another program.
- **Trap:** `drawer.keeping` counts drafts put aside, not saves. It is answered before the save and never covers saves from the context menu.
- **Fix (`19a16d8`):** ask `actions_current()` first; hold a start in `launching` until the game's details arrive; count unanswered saves per game in `drawer.saving`; close open choices in `actions_replaced()`.

### SP-14 · Layout changes under a pointer at rest taken for intent
- **Bad pattern:** a hidden Play button accepted a press after the wall scrolled beneath a still mouse, and a 24 px proximity check meant to stop that also refused good clicks. A menu that grew when a plugin answered late closed the submenu he had open.
- **Traps:** the toolkit picks the hover again after its own scrolls, not after a list the app moves, and not on a press. `Scene.scroll_of` changes with the wheel event, but `rect_of` only with the next frame, so never compare the two.
- **Fix (PR-16A):** note `Scene.hovered()` before the events of a turn, without reading hover in `draw` (SP-11), and treat an unseen button as the cover it lies on, so that a double click still works. Reread an open menu only for pointer movement or a scroll measured from the same frame as its lines.

### SP-15 · A game recommended because you enjoyed another copy of itself
- **Bad pattern:** filtering hidden games at load time lost progress, while excluding visible secondaries only at ranking time still let them inflate trait counts and supply explanations.
- **Fix (PR-17A+, [`merge_recommend_copies`](../core/db/recommend.blood)):** fold history and distinct traits into the launchable primary. Use that same identity for taste, document frequency, candidate selection and anchor exclusion.

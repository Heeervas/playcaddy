# Spotted patterns (anti-patterns caught and fixed)

Recurring design, architecture, UX, Windows-shim, and verification anti-patterns caught in real use and cross-family reviews on PlayCaddy. Read before planning, building, or reviewing a PR so we stop paying twice for the same mistakes as the repo grows.

Complements [STATE.md](../STATE.md) (live status & open gaps). Add a new entry whenever a fix exposes a repeatable pattern; keep each entry short, concrete, and linked to its fix commit.

## Start-of-work checklist (read before planning, building or reviewing)

Coordinators copy the applicable rules into every worker brief; builders check them before handoff; reviewers treat violations in the diff as blocking.

- **A. Windows native hit-testing & C shims**
  - **SP-01 Titlebar `HTCAPTION` exclusions follow top-edge layout changes:** whenever any clickable control moves into `y < 36` (rail, toolbar, brand area), update `pc_gui_route_f11` (`ui/app/feedback.c`) `actions[]` rects so clicks hit `HTCLIENT` instead of dragging/maximizing the window. Linux scene tests and offscreen captures never run Win32 `WM_NCHITTEST`.
- **B. Build/test load & `wheelsdown` hygiene**
  - **SP-02 Never run full Blood suites or `blood build --emit ir` across parallel worktrees:** `blood test` (~2.6 GB/group) and dual-target `blood build --emit ir` (~300 MB IR/target) can exhaust host memory when launched concurrently. Parallel builders run only `blood check --frozen`, `blood lint --frozen`, and targeted `scripts/test.sh -k "<words>"`; full `scripts/test.sh` runs serialized inside `wheelsdown.toml`, and Windows release builds offload to the configured Windows build host via `scripts/win-ui.sh build`.
  - **SP-06 Blood repos do not use Python `.agents/quality.yaml` preflights:** launch Pi Astra workers with `--no-skills --skill .agents/skills/blood/SKILL.md` and validate against `.agents/validation.md` (`blood check`, zero *new* lint findings in touched files, targeted `-k` / serialized `wheelsdown`).
  - **SP-09 Keep tests that call `*_tests.blood` helpers out of production `.blood` files:** put the entire test in a sibling `*_tests.blood` file so release builds exclude the caller and helper together.
  - **SP-10 Never split `blood test` into parallel package-group stores:** in Blood `v0.0.25+`, `blood test <pkg>` also runs tests in dependent packages (transitive reach). Splitting a workspace into 4 `--db` group stores re-executes top-level suites like `playcaddy.gui` 4× (1,237 executions for 511 unique tests), multiplies RAM peak, and defeats incremental verdict caching. Run one `blood --db "$stores/all" test --frozen --engine vm` across the workspace so every test runs once and unchanged verdicts cache across runs.
- **C. Desktop & Fullscreen UX / muscle memory**
  - **SP-11 Keep hover paint-only across the entire scene:** avoid unconditional invalidation, hover reads and state opacity on static screens. See `fb14caf`.
  - **SP-03 No passive `v.decorative()` scrollbars:** every visible scrollbar in a scrollable view (Details list, Dossier, Grid, List) must be genuinely interactive (`v.on_drag` + track click, 12–14 pt hit zone, bypassing `glide_list()` during drag so the thumb tracks the pointer with zero lag).
  - **SP-04 Compose orthogonal filters instead of overloading one mutually exclusive index:** base views/presets (`Todos`, `Instalados`, `Favoritos`, `Recientes`, `Listas`, saved presets) and transient store badges (`Steam`, `Xbox`, `GOG`…) are separate state axes (`BaseView AND StoreBadge`). Clicking a store badge narrows the active view; switching base view resets the transient badge.
  - **SP-05 Never collapse distinct DB fields in UI projections:** when SQLite already holds multiple user-relevant fields (`critic_score`, `community_score`, `user_score`), project all of them into view structs instead of silently dropping two and hardcoding a single fallback.
  - **SP-12 Never act on renumbered keys or unloaded data:** "not read yet" is not "read and empty", and a key that a write renumbers is stale from the moment the write is sent, not from its answer.
- **D. Plugin runtime, defaults & write boundaries**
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

### SP-06 · Global Python `builder-assurance` preflight blocking Blood workers
- **Bad pattern:** invoking `pi --print` without `--no-skills` auto-loaded a global `builder-assurance` skill that aborted with exit 3 (`no .agents/quality.yaml`) before writing any code.
- **Rule:** invoke Pi Astra workers in Blood repos with `--no-skills --skill .agents/skills/blood/SKILL.md` and pass `.agents/validation.md` commands explicitly.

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

### SP-10 · Splitting `blood test` across package-group `--db` stores runs top-level tests 4×
- **Bad pattern:** `scripts/test.sh` split PlayCaddy's 26 packages into 4 parallel `blood test <group>` invocations with 4 separate `--db` stores (`stores/0..3`) plus a 5th store (`stores/program`) for `--emit ir`.
- **Why it was 4× slower:** Blood `v0.0.25` treats `blood test <pkg>` as transitive (running `<pkg>` plus dependents reaching it, including `playcaddy.gui`), so 511 unique workspace tests executed 1,237 times (`playcaddy.gui`'s 137 slowest 1.5–1.9 s VM tests ran 4 separate times!), loading the full workspace 5 times and burning ~7.5 min per PR even on an idle CPU (timing out at 1200 s under load).
- **Fix:** use ONE shared incremental `--db "$stores/all"` store across `check`, `lint`, `build --emit ir`, and a single workspace-wide `blood test --frozen --engine vm` invocation so every unique test runs once and unchanged verdicts stay cached across `wheelsdown` runs.

### SP-12 · Choices offered from details not yet read, or by numbers a save was changing
- **Bad pattern:** the big screen took missing `Details` for "one way to start" and skipped the chooser. Open menus kept action ordinals while a save was reordering them, so a press could start another program.
- **Trap:** `drawer.keeping` counts drafts put aside, not saves. It is answered before the save and never covers saves from the context menu.
- **Fix (`19a16d8`):** ask `actions_current()` first; hold a start in `launching` until the game's details arrive; count unanswered saves per game in `drawer.saving`; close open choices in `actions_replaced()`.

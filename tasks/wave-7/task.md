# Task: Wave 7 — the real UI on the approved directions

- **Classification:** `risk high · size T3 (L) · novelty P2`
- **Authority:** Alberto, 2026-12-27: chose the five directions below and asked for "a polished ui, end product, not a shitty prototype ui". Use Blood's own pieces wherever they exist.
- **Parent plan:** [docs/change-brief.md](../../docs/change-brief.md)
- **Coordinator:** Opus, responsible for the result. Owns every shared file and the landing.

## Approved directions
| Screen | Direction | What it must keep |
|---|---|---|
| Desktop details | Editorial Cinema Split | Full-width art, logo, stat ribbon, tabs |
| Grid and list | Pósters Limpios + Pill Sutil | Clean posters, play on hover, **an inspector that can be switched off** |
| Hub | Warm Atmospheric Lounge | Blurred warm backdrop, amber accent, large rounded hero, shelves |
| Fullscreen | Adaptive Game Aura | Full-bleed art, cover-coloured focus, glass strip, preset bar revealed with Down |
| Settings, F3, themes | Drawer Compacto Sin Fricción | Translucent right drawer over the library, live preview, no modal |

He does not want a copy of Playnite: take the ideas and make them prettier. Everything visible works and shows his real data, or it is not there.

## Ownership
Each track owns its drawing file, its app file and new files named after it. Nobody else edits them.

| Track | Branch | Files | Builder | Reviewer |
|---|---|---|---|---|
| Base + details | `feat/w7-ui-cinema` | everything not listed below | Opus (coordinator) | Astra |
| Posters | `feat/w7-ui-posters` | `ui/renderer/{posters,collection,details}.blood`, `ui/app/posters.blood` | Opus | Astra |
| Hub | `feat/w7-ui-hub` | `ui/renderer/hub*.blood`, `ui/app/hub.blood` | Opus | Astra |
| Aura | `feat/w7-ui-aura` | `ui/renderer/aura*.blood`, `ui/app/aura.blood`, `ui/fullscreen/` | Opus | Astra |
| Drawer | `feat/w7-ui-drawer` | `ui/renderer/drawer*.blood`, `ui/app/{drawer,panels}.blood`, `ui/settings/`, `ui/theme-editor/` | Opus | Astra |
| Facets | `feat/w7-ui-facets` | `ui/renderer/facets.blood`, `ui/app/facets.blood`, `ui/desktop/library.blood` | Opus | Astra |

A track that needs a shared file changed makes the smallest edit, says so in its report, and never reshapes it.

## How a screen plugs in
For a screen `X` (`hub`, `posters`, `aura`, `drawer`, `facets`):
- `ui/renderer/X.blood`: `XMsg` (what a click means), `XView` (what is shown, in `RendererState.chrome.X`), `draw_*`. Drawing never reads disk or database.
- `ui/app/X.blood`: `X_message` (a click), `X_key` (true when it used the key), `X_work` (runs on the service thread, may use `playcaddy.db`), `X_update` (its answer arrives), `X_art` (pictures it is about to draw, most important first).
- Ask for data with `live.pending.push(.X(XAsk...))`; it comes back through `X_update`.
- Pictures: push `ArtWant { key: art_key(size, id), path }` in `X_art`, draw `s.picture(size, id)`. Sizes are in `scene_art.blood`. Draw at the decode size or slightly below: there are no mip levels.
- Sharp main art: `hub_frame`/`hub_subject`, `aura_frame`, then `s.art.hero_for(id)` and `s.art.logo_for(id)`.
- Shared controls are in `kit.blood`: `Look`, `type_font`, `one_line`, `flow_text`, `icon_button`, `primary_button`, `ghost_button`, `chip_button`, `underline_tabs`, `tag_flow`, `meter`, `switch_row`, `slide_bar`, `hint`. Blood's `ui.kit` has only two fixed palettes, so it cannot follow a theme.

## Design rules
1. Look at the render before judging function. Fix the biggest visible cause, then look again.
2. Georgia only for names; numbers always in Segoe semibold. One accent. One radius scale: control 4, cover 10, panel 12; circles only for icon buttons.
3. No neon glow, no pure black, no decorative dots, no duplicated facts. Hairlines only where they organise.
4. Natural Spanish. No em or en dashes and at most one middle dot per line in our own text. Buttons name their result.
5. Charts: calendar axis without gaps, bars up to 24 px with rounded tops and square base, one hue, hover names the value, text never in the data colour.
6. Every control has hover, focus and pressed states, a name and, if it is only an icon, a tooltip. Targets about 40 px.
7. Empty, loading and error states say what to do next. Nothing jumps when data arrives.
8. Mouse, keyboard and controller reach the same things. Motion explains cause; with motion off it snaps.
9. Check 860, 1280, 1920, 2560 and 3440 wide, the longest names, missing art, and zero, one and many.

## Facts that cost time to learn
- The GPU blends translucent fills in linear light: use `tone()` for solid tints; veils only over art.
- Each text run is clipped to its own box and wrapped text ignores `line_height`: use `type_font` and `flow_text`.
- No ellipsis, no wrapping row, no negative margins: `one_line`, `tag_flow`.
- A `rarity_percent` of exactly 100 means unknown: `known_rarity`.
- Completion statuses are his own English names; keep them.
- A capture session is read-only: SQLite refuses writes, and nothing is launched, published or taken from the inbox. A screen's `*_work` gets its connection from `app.database()`, never by opening the file itself.
- On Windows a letter wider or taller than 256 pixels is silently not drawn. Keep type at 176 points or below.
- Of his 2567 visible games 33 have no art at all, 630 no background, 38 no cover and 1142 no logo. Design those states.
- Covers: of 300 measured, 65 % are 3:4 and 25 % are 2:3. A poster box of 0.71 trims about 5 % from either; a 3:4 box cuts the titles of the second kind.
- Store ids must come from the real library, never from memory: Xbox and EA were wrong and a test repeated the mistake, so 917 visible games had no store.
- 1,420 visible games belong to no store. Name their console, if any; nothing for a PC game.
- Text cut although there is room is the most frequent mistake: a label hugging its own width inside a parent that hugs too. Give it a measured width or Fill.
- Hugging children are fitted inside their parent, so a tooltip needs a measured fixed width.
- `scripts/test.sh` shares three places between every worktree and starts a group only when memory allows (a group peaks near 2.5 GB), so a single test does not wait for somebody's whole suite. Use it instead of starting `blood test` by hand.
- The host dithers gradients, not plain fills or pictures. A small blurred picture multiplied down on the CPU shows squares: keep it at full strength and dim it with a gradient rect.
- Pass `decode_art` the size a picture is drawn at; it unpacks a large JPEG no further than that.
- In the photo log `build_us` is our own work; `frame_us` adds the graphics card and any wait for it, so a busy PC inflates it.
- One Blood store runs one command at a time; the Windows PC has one build slot, guarded by `scripts/win-ui.sh`.

- A Blood store belongs to the worktree that made it, whatever folder a command runs in. `scripts/test.sh` keeps one per worktree, also for `-k "words"` and `--native`.
- Only an element with a click feels the pointer. Where a click should do nothing, `.Hub(.Rest)`.
- A new C function must be listed in `ffi.symbols` of `ui/app/package.blood`; only the Windows build notices a missing one.
- The window host keeps a copy of every uploaded picture in main memory (up to 64 MB) and the driver up to three transfer copies. Never enlarge art on the CPU, and let big art go when its page closes (`rest`).
- ClearType must be off before the window opens (`BLOOD_UI_CLEARTYPE=0`): over art it leaves coloured edges.
- Blood accepts the graphics library's headers on Linux only from the system's folders. `scripts/local-ui.sh` shows them there to its own commands and installs nothing.
- One long Astra review at a time: several together run the local router out of memory, and every review comes back empty.

## Checks
`scripts/test.sh`, then `scripts/local-ui.sh` for layout, text and focus on this machine (no Windows fonts, icons or artwork), then `scripts/win-ui.sh shot SCENES OUTDIR` for the final look, speed and memory. Look at every photo. The capture prints frame times, layout and contrast findings. Photographs prove looks only: borderless, controller and sustained frame time need the real window, which opens on his PC only with his OK.

## Written, not proven on Windows (plugin runner)
The web and the sealing of keys go through `core/winhost/bridge.c`, which only the Windows PC can compile. Its new functions were checked on Linux against stand-ins for the shim, nothing more. First things to run there, with `scripts/win-ui.sh test playcaddy.winhost` and a temporary data folder, never his library:
1. One real request to a public page, without any of his data.
2. One test value sealed for a plugin: it opens for that plugin and for no other.
3. Closing the app while a server does not answer: gone in under half a second. On Linux, with a request stuck on purpose: 0.01 s, and 28.8 s when it still waited for the thread.
4. Links: start the app without `--data-dir` where nobody has `playcaddy://`, and open `playcaddy://details/<id>` from Flow Launcher. This writes in his registry, so it waits for his word. It writes, for his user only, `HKCU\Software\Classes\playcaddy` (default `URL:playcaddy` and an empty `URL Protocol`) and `HKCU\Software\Classes\playcaddy\shell\open\command` (default `"<path of PlayCaddy>" "%1"`). To undo it: `reg delete HKCU\Software\Classes\playcaddy /f`; the app writes it again the next time it starts.

## Checkpoint
- 2026-12-27: base, capture tool and Editorial Cinema built on real data; seams above compile.
- 2026-12-27: Astra XHigh review of `f02f7ca..e400fe2`: FAIL, 12 findings, all valid. Fixed here: read-only capture, safe photo names, filter panel width, keys on the lounge, rail position, honest suite exit, picture budget, late art, prose limit, native journey test, inspector tabs and platforms. Suite 639/639, native 15 database and 6 window tests. Second round on `5adbe0a`: FAIL, 8 fixed, 4 partly.
- 2026-12-27: the rest fixed with tests: one gate for keyboard and controller behind the lounge (the test fails without it), photographs replaced only when complete, scroll place kept when the filter panel opens, link names, code bodies. Two rounds is the limit, so nothing lands yet: the first screen's review must cover this commit too. Suite 642/642, native 15 database and 7 window tests.
- 2026-12-27: store ids corrected from the real library (Xbox, EA; Amazon, Xbox Cloud and Oculus added), stores ordered by games held, main platform is his Windows PC, titles file under their first letter. Suite 647/647, native 15 and 7. Photographed: a game with no art at three widths, links by site name.
- 2026-12-27: pictures unpacked at drawn size and cropped in place. Details, five scenes at three widths: private memory peak 117 MB (140 before, on slightly different scenes), 108 at the end; median frame 0.3 to 1.2 ms, worst 5.2 ms, offscreen on a quiet PC. Logos lighten only their dark pieces; `only_a_tool` is shared. Suite 649/649. Still over 120 MB in their last runs, before this change: posters 154, fullscreen 192.
- 2026-12-28: every screen joined in `feat/w7-ui-joined`. First reviews: posters (Astra, two rounds), fullscreen and filters (Neon), drawer and hub (Astra): all FAIL on behaviour, none on design. Each builder fixes its own on top of the joined branch in one round; the coordinator checks the delta. Memory at rest on his PC: details 96 MB, home 85, fullscreen 81, after ten games 115. The PC went offline at 02:00, so the final look, speed and memory of the joined app are still to be measured there.
- 2026-12-28: both Steam plugins on `main` (46 of 46). Fullscreen's five blocking findings fixed, checked and merged into `feat/w7-ui-joined`. Used with real keys and mouse on an invisible screen at 760, 1000 and 2560 wide: the app opens on the game he played last, typing shows the best match, Down leaves the search box, a heading of the table goes back to the first rows.
- 2026-12-28: lounge and settings merged into `feat/w7-ui-joined` after their fixes were checked. A real edit on a scratch copy of his library, with real keys: closing with unsaved changes stops once, the database stays as it was until he saves, and saving writes only what he changed. The panel's notice floats over its foot, so nothing moves while he types.
- 2026-12-28: first real run of all 46 plugins through the runner (`516ee25`), on a scratch copy and without network. Reading and writing work; many plugins ask or answer in shapes the app does not use, so the store and library ones are being corrected in `feat/w7-plugins-library` and the metadata ones follow. Provider keys: typed in the plugin's settings card, sealed with DPAPI, put into the request by the app, never given to the plugin.
- 2026-12-28: filter panel merged, so the UI is complete on `feat/w7-ui-joined`. The blurred picture behind the old pages is gone, and the app no longer reads its theme from whatever folder it is started in. Suite 1016/1016, native 77/77 at the parent of the last commit. Used with real mouse and keyboard: filters from the lounge, by keyboard, search while they are open, and back.
- 2026-12-28: Astra's review of the runner (`516ee25`): FAIL, 15 findings; 13 accepted, one belongs to the Xbox plugin, one rejected. The two that could hurt him: regrouping duplicates could hide games, and a removed game could come back through its title. Keys go through a handle the plugin asks for; the manifest says where the app puts the key.
- 2026-12-28: Astra's review of the joined screens (`0931036`): FAIL, 12 findings, all valid and all where two screens meet: a game opened past a filter, F3 on a lounge card, unsaved changes lost in a refused save or a Windows shutdown, old picture sizes, settings of the sofa not kept. Fixed in `d6f1fd4`. Second round: 9 closed, 7 new, rarer ones, mostly in the keeping of unsaved changes. Fixed in `54189e4`: changes are put aside before each save and the service takes them out when they are stored. Two rounds is the limit; the coordinator checked the last delta.
- 2026-12-28: used in the real window with the keyboard alone, which found what no review had: the editor and the themes opened with the keyboard outside, and most controls did not show where it was. Now each panel opens with the keyboard inside, Tab stays there, and one line drawn over the panel marks the control (`ee225db`). A hard kill with an unsaved edit, a restart, going on with it and saving it: nothing lost.
- 2026-12-28: Tab measured stop by stop at 860, 1280 and 1600 wide, both ways, in the three panels. It never went behind a panel, but it stopped on two invisible click surfaces and Shift+Tab skipped the last controls of a long page. Now it goes round every control in both directions, the line sits exactly on each one, and it waits until the panel stops sliding. Seen in the real window at 860 (Linux).
- 2026-12-28: correction: on Windows the plugin host answers "unsupported" to every web request, and nothing calls the function that seals keys. What was accepted as "web works" was proven only on Linux.
- 2026-12-28: the game's menu against his Playnite one (`feat/w7-ui-menu`): his score, his list, the size on disk, its pictures, the background of the lounge and uninstalling (Steam's own page, otherwise the apps of Windows; never deletes anything itself). Still to come there: the desktop shortcut, after the app registers its links, and the entries of the plugins. To judge on Windows with his artwork: whether a chosen background is strong enough in the lounge.
- 2026-12-28: `feat/w7-ui-joined` landed on `main` at 32a2e46 (suite 1,087 of 1,087, native 49 and 31, Linux only).
- 2026-12-28: Astra on the menu and on the late UI fixes: FAIL twice over, 14 findings. Fixed: a second save before the answer, a save and a crash (every save has a number, written with its game in one transaction, so the next window knows what was stored), closing waits for the last word on unsaved changes, changes to a game that is gone stay until he lets them go, the keyboard in an editor without a game, his playlist (an emptied one stays empty, lost games stay, other lists are not written), measuring (part of a size is not stored, and what he writes meanwhile wins), the focus in the lounge's list, and the background of a hidden game. Kept on purpose: a power cut loses up to two seconds of typing; a game leaves every playlist that has it, because he sees them as one; Steam itself guards its uninstaller while a game runs.
- 2026-12-28: Astra's second and last round on the menu (5db0c26): FAIL, nine smaller findings, all fixed with a test each, except that settings are read again for a second before the window gives up, which has none: a second save goes exactly as it was when he pressed it; a save also writes what is put aside, in the same transaction; a game he removes takes its unsaved changes and its lounge light with it, because SQLite can give its number to another game; hiding refreshes the lounge; a search asked for from the menu does not take the keyboard once he moves; the lounge keeps the keyboard in sight when Enter goes to another tab; measuring ends with its window. Checked by the coordinator.
- 2026-12-28: `feat/w7-ui-menu` landed on `main` at 4a01864 (suite 1,111 of 1,111, native 52 and 34, Linux only).
- 2026-12-28: descriptions are shown as text in the editor, and the details page understands every character code. 2,908 of his 3,126 descriptions have markup. A line he does not touch keeps its own, byte for byte: checked with all 3,126 in a test that is not kept (28,134 edits, none read back wrong; five descriptions whose shop sent its tags as text are tidied when he changes them). A click in a long text now puts the caret there (it always went to the start), and the box is outlined once.
- 2026-12-28: Neon on the descriptions (a0e7b7a): FAIL, six findings. A new text lost its blank lines, a typed `<b>` became a tag and a typed `&amp;` lost its code: fixed, with a last check that gives up markup before words. Kept: a blank line beside a heading or a list always comes back, and two edits far apart in a text of thousands of lines can lose bold words between them (one game). Again over his 3,126 descriptions, now with several edits at once and whole new texts: 25,008 tries, no word wrong.
- 2026-12-28: Astra's second and last round on the store and library plugins (9a8ad41) and on the kit with the 17 metadata plugins (eecefa3): FAIL both. Fixed or being fixed: an answer of Steam could erase the date of an achievement; a removed game's number could go to another game; his word about two copies lost to a guess by year. Left on purpose: strict checks of the parts of an answer that are not read.
- 2026-12-28: `feat/w7-ui-prose` landed on `main` at f2930cf after Neon's second round (PASS); suite 1,115 of 1,115, native 53 and 35, Linux only.
- 2026-12-28: 63 of his 83 installed games had no way to start after the migration, because Playnite starts them through its store plugins. The runner's branch builds the store's link when a game has no action of its own. The emulator games came with the emulator's name and no program: the app now fills in the program and arguments when it opens the library (Yuzu and Cemu, his two). Nothing has been started on Windows yet.
- 2026-12-28: the runner, 18 store and library plugins and 17 metadata plugins joined in `feat/w7-plugin-menu` with the menu and the cards of all 46. What works on the whole library is a button on the plugin's card; the game's menu has only what is about that game. An answer may carry several pieces (`more`). The coordinator read the whole last delta of the runner (18 fixes).
- 2026-12-28: correction: the menu and the cards had been called clean; Neon found a plugin's section drawn twice and a plugin that stayed on the page after it was turned off. Both fixed before joining.
- 2026-12-28: Neon (window, words, photographs) and Astra (kit, reads, plugins that change his data) on d4bfc4f: FAIL both, 21 findings. Fixed with a test each: a press that ended between two looks left "En marcha" for ever; one that could not start said nothing; the menu moved under the mouse when a plugin answered late; a mouse that only shook took the choice from the keyboard; English and untrue sentences. From Astra: closing the app in the middle of a press did it again at the next start, which could take back his choice or open a game (now it ends there and says so); a button of Duplicate Hider named a copy by its place; a list of Listicles longer than one page could be cut; a name too long to write back was dropped; two links that differ in the end of their question became one; Ludusavi's error code was not read; Sunshine wrote over an `apps.json.bak` that may be his; a late first piece of an old run threw away the newer one. Not done: a percentage for Game Relations.
- The queue's own checks against a real database were in no script. They are a native test now.
- 2026-12-28: full run of 0f5cf53, which contains `main` f2930cf: 273 + 174 + 285 + 433 passed, native 107 + 55, plugins 7 of 7, no failure and no skip. Seen in an invisible real window with his library: 14 cards, the game's menu and its Plugins list, also at the lower right corner. Not compiled or run on Windows.
- 2026-12-28: the program could not be built for Windows although every check and test passed: `core/winhost/bridge.c` included a file outside its package (on `main` since 77904d7), and the reading of the installed games used a service that a worker may not reach. `blood check` and the tests do not see either. Fixed in `feat/w7-finish`; `scripts/test.sh` now builds the whole program up to its intermediate code for Linux and Windows. The C is still not compiled against Windows headers.
- 2026-12-28: Astra on the store reading (011d910) and on the moving previews (b1c3565): FAIL both. The stores' findings are fixed, one of low worth left; the coordinator read the delta. The previews' eight are being fixed.
- 2026-12-28: four plugins that only said "Todavía no puede" now work, tried in the invisible real window with his library, except Steam Trailers, which has only seen stand-ins (the addresses of Steam were checked by hand). Media Tools no longer promises to shrink pictures: his covers weigh 0.3 MB each. It counts what is missing (38 covers, 630 backgrounds, 1,142 logos, 156 icons, 736 games without any video) and can keep a list of each.
- 2026-12-28: found while looking at that: a plugin's list was stored as one more playlist, so the lounge would have shown some 2,000 games as those he means to play. Plugin lists are now their own kind, and the filters have "Lista", with his lists and theirs.

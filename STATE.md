# PlayCaddy — Current State

- **Updated:** 2026-12-28
- **Authority:** full autonomous execution by Alberto (2026-12-27); private repo `https://github.com/Heeervas/playcaddy`; every branch lands with `wheelsdown`.
- **Stack:** Blood `v0.0.25`, `pkg/ui` pinned to `anomalyco/blood@8a1f6ff2`; Windows C11 shims (`core/winhost/shims/`); .NET 8 one-time importer (`importer/`).
- **Active task:** [tasks/wave-7/task.md](tasks/wave-7/task.md): the real UI on the five approved directions. It owns the plan, file ownership and design rules.
- **Design brief:** [docs/change-brief.md](docs/change-brief.md)

## Done on `main`
- Earlier waves: engine, database and its view queries, importer (his 3,423 games, 0 errors, no media re-downloaded), theme engine, plugin host, fullscreen shell, Flow Launcher plugin.
- The whole new UI: details, grid and list, lounge, fullscreen, settings with editor and themes, filter panel, the game's right-click menu, descriptions edited as text, saves and drafts that survive a crash. Not yet seen on his PC since the parts were joined.
- The 46 plugins inside the app: it runs them, one child each, with their pages, menus, cards, settings, keys and web requests, and says what each one is doing. Used on this Linux machine in a real window with a copy of his library. **None of the Windows code of this part has been compiled against real Windows headers or run on his PC.**
- Receipts live in each wave's task record; commands and gates in [.agents/validation.md](.agents/validation.md).

## In progress
| Branch | What |
|---|---|
| `feat/w7-finish` | Everything below, joined; its full run waits for the video fixes. The stores read what is installed on his PC (Epic, GOG, EA, Steam), the library is brought up to date at the start and once a day, and plugins hear when a game starts and ends. Now Playing, Simple Game Import, Steam Trailers and Media Tools do their work. The library is filtered by its lists. **It also makes the program buildable for Windows again: `main` at 3e6e685 is not** |
| `feat/w7-video-frames` | Moving previews in fullscreen: Astra found 8 faults, being fixed |

Waiting for Alberto: signing in to the stores (it means that the app introduces itself as each store's own program); Windows headers for this machine, to compile the C code here; his PC.

## Known gaps
- Plugins that cannot do their work yet: Battle.net, Ubisoft and PlayStation (signing in, or files that are not text) and PlayState (its Windows program). Ludusavi, Sunshine and Xbox need their Windows programs built. Flow Exporter does nothing: the app writes that file itself. Steam Trailers has not been tried in the app with the real web.
- Private memory at rest on his PC: details 96 MB, hub 85, fullscreen 81, after ten games 115; the limit is 120. To be measured again on the finished UI.
- Not proven on a real visible window since the redesign: 144 Hz frame time, borderless, controller. Opening one on his PC needs his OK.
- `pc-alberto` is reached through one SSH channel at `/run/user/1000/playcaddy-win.sock`, opened with a password: never close it, one command at a time. The PC went off on 2026-12-28 at 02:00 and only Alberto can open it again. `scripts/win-ui.sh` queues builds and photographs.

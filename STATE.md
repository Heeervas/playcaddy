# PlayCaddy — Current State

- **Updated:** 2026-12-28
- **Authority:** full autonomous execution by Alberto (2026-12-27); private repo `https://github.com/Heeervas/playcaddy`; every branch lands with `wheelsdown`.
- **Stack:** Blood `v0.0.25`, `pkg/ui` pinned to `anomalyco/blood@8a1f6ff2`; Windows C11 shims (`shims/windows/`); .NET 8 one-time importer (`importer/`).
- **Active task:** [tasks/wave-7/task.md](tasks/wave-7/task.md): the real UI on the five approved directions. It owns the plan, file ownership and design rules.
- **Design brief:** [docs/change-brief.md](docs/change-brief.md)

## Done on `main`
- Earlier waves: engine, database and its view queries, importer (his 3,423 games, 0 errors, no media re-downloaded), theme engine, plugin host, fullscreen shell, Flow Launcher plugin, all 46 plugins (they sync and answer in tests; the app does not run them yet).
- Receipts live in each wave's task record; commands and gates in [.agents/validation.md](.agents/validation.md).

## In progress
| Branch | What |
|---|---|
| `feat/w7-ui-joined` | Every screen of the new UI together: details, grid, table and fullscreen reviewed and fixed. Lands when the three below are in |
| `feat/w7-ui-drawer` | Settings, game editor, theme studio, menu. Fixing its first review |
| `feat/w7-ui-hub` | Hub, statistics, year, playlists. Fixing its first review |
| `feat/w7-ui-facets` | Filter panel, 18 facets. Fixing its first review |
| `feat/w7-plugin-runner` | Running the 46 plugins from the app: menu, badges, jobs. Paused behind the drawer |

## Known gaps
- Private memory at rest on his PC: details 96 MB, hub 85, fullscreen 81, after ten games 115; the limit is 120. To be measured again on the finished UI.
- Not proven on a real visible window since the redesign: 144 Hz frame time, borderless, controller. Opening one on his PC needs his OK.
- `pc-alberto` is reached through one SSH channel at `/run/user/1000/playcaddy-win.sock`, opened with a password: never close it, one command at a time. The PC went off on 2026-12-28 at 02:00 and only Alberto can open it again. `scripts/win-ui.sh` queues builds and photographs.

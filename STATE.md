# PlayCaddy — Current State

- **Updated:** 2026-12-27
- **Authority:** full autonomous execution by Alberto (2026-12-27); private repo `https://github.com/Heeervas/playcaddy`; every branch lands with `wheelsdown`.
- **Stack:** Blood `v0.0.25`, `pkg/ui` pinned to `anomalyco/blood@8a1f6ff2`; Windows C11 shims (`shims/windows/`); .NET 8 one-time importer (`importer/`).
- **Active task:** [tasks/wave-7/task.md](tasks/wave-7/task.md): the real UI on the five approved directions. It owns the plan, file ownership and design rules.
- **Design brief:** [docs/change-brief.md](docs/change-brief.md)

## Done on `main`
- Earlier waves: engine, database and its view queries, importer (his 3,423 games, 0 errors, no media re-downloaded), theme engine, plugin host, fullscreen shell, Flow Launcher plugin, 44 of 46 plugins.
- Receipts live in each wave's task record; commands and gates in [.agents/validation.md](.agents/validation.md).

## In progress
| Branch | What |
|---|---|
| `feat/w7-ui-cinema` | Shared UI base, offscreen photographs, details screen. In review |
| `feat/w7-ui-posters`, `feat/w7-ui-hub`, `feat/w7-ui-aura` | Grid and list, hub, fullscreen. Being built |
| `feat/w7-ui-drawer`, facets | Settings, theme studio, game editor, menu; filter panel. Next |
| `feat/w3-pilots-steam` | The last two plugins: `steam-library`, `steamgriddb` |

## Known gaps
- Private memory peaks at 120 to 159 MB while photographing; the target is 120 MB. Not measured yet on the finished UI.
- Not proven on a real visible window since the redesign: 144 Hz frame time, borderless, controller. Opening one on his PC needs his OK.
- `pc-alberto` is reached through one SSH channel at `/run/user/1000/playcaddy-win.sock`, opened with a password: never close it, one command at a time. `scripts/win-ui.sh` queues builds and photographs.

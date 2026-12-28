# PlayCaddy — Current State

- **Updated:** 2026-12-28
- **Authority:** full autonomous execution by Alberto (2026-12-27); private repo `https://github.com/Heeervas/playcaddy`; every branch lands with `wheelsdown`.
- **Stack:** Blood `v0.0.25`, `pkg/ui` pinned to `anomalyco/blood@8a1f6ff2`; Windows C11 shims (`shims/windows/`); .NET 8 one-time importer (`importer/`).
- **Active task:** [tasks/wave-7/task.md](tasks/wave-7/task.md): the real UI on the five approved directions. It owns the plan, file ownership and design rules.
- **Design brief:** [docs/change-brief.md](docs/change-brief.md)

## Done on `main`
- Earlier waves: engine, database and its view queries, importer (his 3,423 games, 0 errors, no media re-downloaded), theme engine, plugin host, fullscreen shell, Flow Launcher plugin, all 46 plugins (they sync and answer in tests; the app does not run them yet).
- The whole new UI: details, grid and list, lounge, fullscreen, settings with editor and themes, filter panel. Every review finding answered; not yet seen on his PC since the parts were joined.
- Receipts live in each wave's task record; commands and gates in [.agents/validation.md](.agents/validation.md).

## In progress
| Branch | What |
|---|---|
| `feat/w7-plugin-runner` | The app runs the plugins. Reading, writing and pictures work. **On Windows no plugin reaches the web yet**: that and sealing keys are being connected, and count as proven only once tried on his PC. Then keys, and showing in the app what plugins offer |
| `feat/w7-plugins-library` | 18 store and library plugins made to fit the runner |
| `feat/w7-plugins-metadata` | 17 metadata plugins, the same. Nine local ones come after |

## Known gaps
- Private memory at rest on his PC: details 96 MB, hub 85, fullscreen 81, after ten games 115; the limit is 120. To be measured again on the finished UI.
- Not proven on a real visible window since the redesign: 144 Hz frame time, borderless, controller. Opening one on his PC needs his OK.
- `pc-alberto` is reached through one SSH channel at `/run/user/1000/playcaddy-win.sock`, opened with a password: never close it, one command at a time. The PC went off on 2026-12-28 at 02:00 and only Alberto can open it again. `scripts/win-ui.sh` queues builds and photographs.

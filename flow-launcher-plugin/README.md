# PlayCaddy for Flow Launcher

Native C# plugin: search the PlayCaddy library with `pc` and launch a game with
Enter, whether PlayCaddy is running or not. It never opens PlayCaddy's database.

| Query | Finds |
|---|---|
| `pc witcher` | Fuzzy match on title and sorting title; case and accents do not matter |
| `pc !installed witcher` | Installed games only |
| `pc !fav` | Favorites |
| `pc !fav !installed portal` | Both filters, in any order |

A row reads `★ Steam · Instalado · 42 h 30 min · HLTB 12 h / 24 h`: favorite, store,
status, playtime, HowLongToBeat main / main + extra. Texts are Spanish on a Spanish
interface and English otherwise.

| Key | Action | Link |
|---|---|---|
| Enter | Launch game | `playcaddy://launch/<id>` |
| Context menu 1 | Open details in Desktop | `playcaddy://details/<id>` |
| Context menu 2 | Open in Fullscreen | `playcaddy://fullscreen/<id>` |
| Context menu 3 | Toggle favorite | `playcaddy://favorite/<id>` |

## How it works

- **Search** asks a running PlayCaddy (`flow.search`, JSON-RPC 2.0, one line per
  message) over a named pipe owned by the same user, for at most 150 ms. If there is
  no usable answer it searches `%LOCALAPPDATA%\PlayCaddy\flow.json` instead, and does
  not try the pipe again for 3 seconds.
- Live results are authoritative for title, subtitle, icon and favorite state.
  `flow.json` only enriches missing optional metadata (such as HLTB when not
  already present in the live subtitle, or an empty live icon).
- **Actions** always use deep links. PlayCaddy hands them to the running instance or
  starts, and delivers each one once. `flow.action` is not used: it has no
  acknowledgement, so a retry could launch or toggle twice.
- **`flow.json`** is parsed again only when its time or length changes. A file that
  Core would reject is ignored and the last good one stays in use.

**Current limit:** Core routes `flow.search` but does not serve a pipe yet, so today
every search uses `flow.json`. The pipe name `PlayCaddy.Flow.v1` is this plugin's
proposal; change `PipeName` if Core settles on another one.

## Settings

`%APPDATA%\FlowLauncher\Settings\Plugins\PlayCaddy.FlowPlugin\Settings.json`; restart
Flow Launcher after editing. The keyword is changed in Flow Launcher itself.

| Setting | Default | Meaning |
|---|---|---|
| `ProjectionPath` | `""` | Another local `.json` projection; network paths, devices, streams and other extensions are ignored |
| `LiveSearch` | `true` | Ask a running PlayCaddy first |
| `PipeName` | `""` | `PlayCaddy.Flow.v1` |
| `TimeoutMs` | `150` | 10–1000 |
| `MaxResults` | `20` | 1–100 |
| `Language` | `""` | `es`, `en`, or the interface language |

## Build, test and install

Needs the .NET 8 SDK; Flow Launcher does not have to be installed.

```powershell
dotnet test PlayCaddy.FlowPlugin.Tests
dotnet publish PlayCaddy.FlowPlugin.csproj -c Release -f net8.0-windows -o "$env:APPDATA\FlowLauncher\Plugins\PlayCaddy"
```

It needs Flow Launcher 2.0 or later: 1.x runs on .NET 7, which cannot load .NET 8 code.

`net8.0-windows` is the plugin, built against the `Flow.Launcher.Plugin` 4.7.0 SDK (the
last one for .NET 8). Do not copy `Flow.Launcher.Plugin.dll` next to it; Flow Launcher
provides its own. `net8.0` leaves out `src/Flow/`, so everything else can also be
tested on other systems with `dotnet test PlayCaddy.FlowPlugin.Tests -f net8.0`.

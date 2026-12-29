# PlayCaddy for Flux Launcher

Search the local `flow.json` index with `pc`. The plugin reads the latest projection on each query, even when PlayCaddy is closed. It never opens SQLite or contacts a store.

## Build and install

From this directory on Windows x64 with Blood **0.0.25** and its native toolchain:

```powershell
blood check
blood lint
blood test
blood build --release -o PlayCaddyFluxPlugin.exe
```

Copy `plugin.json` and `PlayCaddyFluxPlugin.exe` into their own Flux plugin directory. Restart Flux after installation. Avoid assigning `pc` to another plugin. This package has no external dependencies and is outside the root Blood workspace.

The plugin looks for `settings.json` beside its executable once at startup, regardless of Flux’s working directory. If it cannot determine its executable directory, it exits with code 2. Restart Flux after changing settings to load the new profile.

By default the index is `%LOCALAPPDATA%\PlayCaddy\flow.json` and `PlayCaddy.exe` must be on the executable search path. To override, create a private UTF-8 `settings.json` beside the plugin executable. Use absolute paths so the index, launcher and profile also work from any working directory. For example:

```json
{
  "projection_path": "D:\\Library\\flow.json",
  "playcaddy_exe": "D:\\Apps\\PlayCaddy\\PlayCaddy.exe",
  "data_dir": "D:\\Library"
}
```

All keys are optional. `data_dir` selects the profile for actions and supplies the index directory unless `projection_path` overrides it. Keep both paths on the same profile: game IDs are local. Open PlayCaddy once to publish the index. Missing or unreadable indexes give no matches.

## Search and act

Enter launches the selected game. Combine modifiers in any order, for example `pc !fav !inst !open cafe`.

| Modifier | Effect |
| --- | --- |
| `!fav`, `!favoritos` | Favorites only |
| `!installed`, `!instalados`, `!inst` | Installed only |
| `!open`, `!details`, `!detalles` | Open desktop details |
| `!fs`, `!fullscreen` | Open in fullscreen |

The first 16 matches favor exact titles and prefixes over initials and single-term subsequences. Search includes sorting titles and ignores case and Latin accents.

`Executable_V2` uses one JSON-RPC 2.0 message per UTF-8 line over stdio. A `query` such as `{"jsonrpc":"2.0","id":1,"method":"query","params":[{"search":"!fav"},{}]}` returns rows in `result.result`. `launch` and `execute` accept only `playcaddy://launch/`, `details/`, `fullscreen/` or `favorite/` followed by decimal digits (64 characters total at most), and start PlayCaddy directly without a shell. `close` and `reload_data` exit the plugin cleanly without replying. Success means the process detached, not that the game has started.

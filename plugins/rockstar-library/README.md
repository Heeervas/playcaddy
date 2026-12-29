# Rockstar Games Library

Discovers locally installed Rockstar Games Launcher titles on Windows through brokered `fs.read` (`scope = "rockstar"`).

## Local Discovery

`library.sync` and `rockstar.sync` parse:

- `titles.dat` (both JSON and INI/section key-value formats);
- `launcher_config.json` / `launcher_config.dat` (`launcherExe` / `launcherPath`);
- local single-title manifest JSON files.

Games are keyed by their canonical lowercase Rockstar `titleName` (e.g. `gta5`, `rdr2`, `lanoire`, `mp3`, `bully`). Emits direct executable actions when a safe `launchExe` is declared, and `Launcher.exe -minmodeApp=<titleName>` actions when the launcher executable is known.

## Tests

From the repository root: `scripts/test.sh --plugins`.

See [LICENSE](LICENSE).

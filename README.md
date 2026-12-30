# PlayCaddy

PlayCaddy is a local-first game library and launcher for Windows x64. Browse a collection on the desktop or in fullscreen, search across stores, and launch games without keeping a separate library manager running.

**Alpha:** This is a source build, not a supported release. Store sign-in and several integrations are incomplete. The redesigned UI still needs Windows performance, controller and focus testing. Use a disposable profile and a backed-up snapshot for import experiments. See [current status](STATE.md).

## Local imports

Use **+ Añadir → Importar títulos** to preview pasted titles, CSV/TSV or JSON, or to import up to ten lists from `plugin-files/simple-game-import/` in your data folder. See the [formats and limits](docs/contracts/manual-library-v1.md). **Ajustes → Biblioteca y fuentes** scans `plugin-files/extra-metadata/games/<legacy_guid>/` for Playnite logos, trailers and music. **Gestionar** rescans one Playnite game. Music is indexed only. Neither operation moves your files.

## How it works

- **One UI and library.** Blood powers a native D3D12 renderer with DirectWrite. Desktop and fullscreen share SQLite (`bsqlite`), search, jobs and [declarative TOML themes](docs/contracts/theme-v1.md).
- **26 independent plugin packages.** La Poda is complete: 13 stores, 2 public sources and 11 optional plugins. Each lives in `plugins/<slug>/`. The 23 Lua packages run in a restricted child process. Three external workers require explicit trust and are **not sandboxed**. Both use JSON-RPC 2.0 over stdio. Background work reports to the Activity Drawer instead of opening dialogs.
- **Optional Playnite migration.** The [.NET importer](importer/) reads a closed-library snapshot. It copies mutable extension data and can reuse immutable media via NTFS hardlinks. See the [migration contract](docs/contracts/import-v1.md) before importing.
- **Flow Launcher.** The [C# integration](flow-launcher-plugin/README.md) searches a local index using `pc`, `!fav` and `!installed`, and opens games via deep links. It doesn't write to the database. Live IPC is not required for index search.

## Native tools

**Mi partida** shows how you got each game, how it felt and its place in ordered lists. Existing LootLog, MindGame and Listicles data stays in the same profile. In **Biblioteca y fuentes**, search for duplicate genre, company and series names before choosing which to unify.

- **Duplicate games:** In **Biblioteca y fuentes**, review similar editions and confirm same-title games released years apart. **Agrupar copias ahora** applies the groups. Under **Detalles → Otras copias**, choose the primary, open an installed copy or separate a game. Existing Duplicate Hider decisions carry over.
- **OBS:** In **Ajustes → Datos y privacidad → Integraciones**, enable **Archivo de juego en curso (OBS)**. Point a text source at `<data_dir>/plugin-files/now-playing/now-playing.txt` (the same path used by the archived plugin). The file is empty for hidden games and after play. Profiles that enabled the old plugin and already have this file keep the output automatically unless they opted out or kept a local `now-playing` plugin package.
- **Links:** **F3 → Enlaces → Ordenar enlaces** previews repairs in the draft. Choose **Guardar** or **Descartar**.
- **Hub → Resumen del año:** See your most played genres and stores. First plays appear only when earlier history exists.

## Local diagnostics

Choose **Ajustes → Diagnóstico → Abrir carpeta de logs** to open the current profile’s `logs` folder. `playcaddy.log` has UTC timestamps and rotates to `playcaddy.log.1` at 2 MiB. Only one backup is kept. Logging is local and best-effort; a full or unwritable disk does not prevent sign-in or launch.

The log records operations, status codes and failure reasons, not request headers, response bodies or callback contents. Unknown plugin error text is withheld rather than copied verbatim. Check the profile path, game IDs and network locations before sharing excerpts.

## Build from source

On Windows 10/11 (x86-64-v3), install [Blood v0.0.25](https://github.com/anomalyco/blood/releases), Git, Clang 16+ with `lld-link`, the MSVC x64 build tools and the Windows SDK. Use a developer PowerShell with these tools on `PATH`. From the checkout root, with access to the dependencies pinned in `package.lock`:

```powershell
blood check --frozen
blood build --frozen --release playcaddy.gui.main -o playcaddy.exe
.\playcaddy.exe --data-dir .\scratch\profile
```

The program carries its own icons, and neither this build nor `scripts/win-ui.sh` needs a resource compiler: `windows.icon` in `ui/app/package.blood` gives the `.exe` the default one, and `ui/app/icons/icons.h` holds the pictures the open window changes between. After changing the artwork, run `python3 ui/app/icons/make_icons.py ART_FOLDER` (Pillow and numpy) and keep what it writes.

The importer and Flow plugin are separate .NET 8 projects. Build the importer with `dotnet build importer/PlayCaddy.Import.csproj -c Release`. For Flow Launcher 2.0+, follow the [plugin build and installation steps](flow-launcher-plugin/README.md).

### Optional Linux development tools

`scripts/test.sh` and `scripts/local-ui.sh` use `BLOOD` if set, then `blood` on `PATH`, then `$HOME/.local/blood/blood`. Set `BLOOD_CC` to select Clang. Local offscreen capture also needs bubblewrap and wgpu-native v29 (`PLAYCADDY_WGPU`, default `$HOME/.local/wgpu-native`).

For remote builds, use a trusted Windows SSH destination with noninteractive access, PowerShell, `tar` and `blood` on its `PATH`. Pre-create a **dedicated disposable** build directory with Blood's offline package cache under `pkg-cache\pkgs`. The script uploads worktree sources, including unignored new files, and replaces the remote `repo` subdirectory on each build.

```bash
export PLAYCADDY_WIN_HOST=windows-builder   # SSH alias or user@host
export PLAYCADDY_WIN_BUILD_DIR='D:\PlayCaddy\build'
scripts/win-ui.sh build

# Only for shot/again: a separate test profile containing playcaddy.sqlite
export PLAYCADDY_WIN_DATA='D:\PlayCaddy\sample'
scripts/win-ui.sh shot scenes.txt scratch/shots
```

`again` reuses the last executable. Set `PLAYCADDY_WIN_SOCK` only to reuse an existing SSH control socket for that destination. Serialize access and never close a shared connection. Keep machine settings, profiles and captures out of Git.

## Write a plugin

1. Create `plugins/<slug>/` with `plugin.toml`, `src/main.lua`, `tests/`, `README.md` and a license. See [the archived Simple Game Import](archived-plugins/simple-game-import/) for an example without network access.
2. Declare `protocol = 1`, `runtime = "lua"`, the entry point, minimal permissions, actions and UI slots. Manifests are discovered automatically; there is no central registration file.
3. Implement only the handlers you need with the host-provided `caddy` kit. The [plugin contract](docs/contracts/plugin-v1.md) includes complete Lua examples and the broker's error responses. Add tests and run `scripts/test.sh --plugins` on Linux.

## Credits

**CustomNovaX** inspired PlayCaddy’s desktop layout, and **Aniki ReMake** inspired its fullscreen console layout.

[Contributing](CONTRIBUTING.md) · [Security and private reporting](SECURITY.md) · [MIT license](LICENSE)

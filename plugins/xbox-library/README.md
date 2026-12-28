# Xbox Library

**Full Access / Trusted — disabled until explicitly approved in Settings →
Plugins & Permissions.** An external worker is needed for WinRT and local Gaming
Services inventory. Run headless with redirected stdio in the launcher's Job
Object (cleanup and resource limits, **not** a sandbox). The worker never
launches games, creates windows, opens a login dialog or accesses Playnite.

## Windows x64 package

Use an isolated Python 3.12 build environment with PyInstaller 6 and the four
Python/WinRT 3.2.1 projections below. From this directory:

```bat
py -3.12 -m pip install PyInstaller==6.16.0 winrt-Windows.Management.Deployment==3.2.1 winrt-Windows.ApplicationModel==3.2.1 winrt-Windows.Foundation==3.2.1 winrt-Windows.Foundation.Collections==3.2.1
py -3.12 -m PyInstaller --onedir --console --name xbox-library --specpath build --collect-all winrt src/worker.py
```

Keep `dist/xbox-library/` intact, including the native WinRT extensions. The
parent uses `CREATE_NO_WINDOW`, not `--windowed` (which disables stdio). Do not
commit build output. Offline Linux tests need only Python 3.11+:

```sh
python3 -B -m unittest discover -s tests -v
```

## Sync

`library.sync` and **Buscar los juegos de Xbox instalados en este PC** (`xbox-library.sync`) read the packages of
his Windows user (`PackageManager`, with a bounded AppxManifest.xml and MicrosoftGame.config) and the 64-bit HKLM
`SOFTWARE\Microsoft\GamingServices\PackageRepository\Root` installation subkeys. A package is a game by its
category, extension, Xbox Live protocol, configuration or Gaming Services entry; one without any of these is missed.

- **A game is its package family name** (`Publisher.Name_8wekyb3d8bbwe`), the id under which Playnite filed the Xbox
  games. Several applications of one family are one game. A registry row with only a title id, and the few imported
  games filed as `CONSOLE_<title>`, have no family: they are left out, or they would be there twice.
- The app receives `store_game_id`, `is_installed` and `install_directory`, 50 games at a time, and `name` only for a
  new game: the one he already sees stays. A new game without a real name is not added.
- With an account (`auth.request` gives a handle) the TitleHub history adds the games he played that carry a family.
  History never says what is installed.
- Everything only adds. What is missing or unreadable is never taken as "not installed".

`xbox-library.sign-in` asks the app to open his sign-in. The worker never sees a password or a token.

**Not possible or not tried yet:** the app has no Xbox sign-in. The inventory has not been run on Windows, the tests
use synthetic packages. How to open an Xbox game (`shell:AppsFolder\<family>!<app>`) is read but not proposed: the
app would need the permission to store actions that open a program.

## On a game

`game.badges` shows the store and `game.context_actions` the button above, only on games that have this store among
their `sources`. `settings.xbox-library` shows whether the account is connected, the last sync and how many games there are.

## Wire

One UTF-8 NDJSON request per direction at a time (1 MiB frame limit), as in `docs/contracts/plugin-v1.md`. An optional
`deadline_ms` is absolute Unix time. A `cancel` notification during a call to the app ends the request once the app
has answered. Nothing stays between requests.

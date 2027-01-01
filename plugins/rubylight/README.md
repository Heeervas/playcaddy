# Rubylight

Publishes **PlayCaddy (Fullscreen)** with one click and individual games (including local cover art via `image-path`) to Rubylight's `apps.json`.

## Auto-detection & settings
If **Archivo apps.json de Rubylight** (`apps_path`) is left empty, the worker looks for Rubylight's `apps.json` in order:

1. `%ProgramData%\Butterpollo\config\apps.json` (default Windows Service install)
2. `%LocalAppData%\ButterpolloRust\config\apps.json` (portable host)
3. `%LocalAppData%\Rubylight\config\apps.json`

For **PlayCaddy (Fullscreen)**, set **Ejecutable PlayCaddy.exe (para Fullscreen)** (`playcaddy_exe`), or leave it empty to auto-detect `%LocalAppData%\Programs\PlayCaddy\PlayCaddy.exe`.

## Lossless editing & safety
- Preserves every top-level Rubylight key (`apps`, `env`, `sync-owner-version`, etc.) and every existing application entry untouched (`uuid`, `virtual-display-mode`, `virtual-display-layout`, `config-overrides`, `auto-detach`, `wait-all`, `prep-cmd`, `playnite-fullscreen`, etc.).
- Only manages entries explicitly owned by `"playcaddy-entry": "fullscreen"` or `"playcaddy-game-id": "<id>"`.
- Escapes `$` as `$$` in display names so Rubylight does not expand environment variables.
- References existing local PNG/JPG/WebP covers read-only via `image-path` without mutating original media files.
- Writes a backup to `apps.json.playcaddy.bak` before atomically replacing `apps.json`, and aborts if `apps.json` changed concurrently.
- Individual games launch via `playcaddy://launch/<id>`, which requires enabling **Abrir juegos desde fuera** in PlayCaddy Settings.

## Permissions & Windows Service folder
The default Windows Service folder `C:\ProgramData\Butterpollo\config` is normally writable only by administrators. PlayCaddy never elevates or modifies ACLs silently: when `apps.json` is read-only, the settings card reports `Solo lectura`, writes leave `apps.json` untouched, and the error returns a copy-ready JSON entry to paste into the Rubylight web console (`https://127.0.0.1:47990`).

## Full access
This plugin runs as a `trusted-worker` external process (not inside the Lua sandbox) because it reads and writes another program's local `apps.json`. It uses zero network access, spawns no child processes, and creates no windows.

## Building on Windows
The host launches `dist/rubylight-worker.exe` (not committed to git). With Python 3.12 in PowerShell:

```powershell
cd plugins\rubylight
py -3.12 -m pip install pyinstaller
py -3.12 -m PyInstaller --clean --onefile --console --name rubylight-worker src\main.py
```

Keep `--console` so stdio JSON-RPC works (PlayCaddy hides the console window). Verify with:

```powershell
'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocol":1}}' | dist\rubylight-worker.exe
```

## Tests
```bash
python3 -B -m unittest discover -s plugins/rubylight/tests -v
```

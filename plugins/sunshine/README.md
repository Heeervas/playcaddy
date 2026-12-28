# Sunshine

Puts a game in Sunshine's list, so that he can start it from another device, or takes it out. The menu of each game has the button and
the settings say how many are there. He chooses Sunshine's `apps.json` in the settings of the plugin, usually
`C:\Program Files\Sunshine\config\apps.json`.

Sunshine starts the game through `playcaddy://launch/<number>`, and those links work only when he has turned them on in
PlayCaddy's settings; they are off at first, and the card of the plugin says so. The plugin
changes only the entries that carry its own `playcaddy-game-id`. His own apps and the rest of the file stay as they are, and so does
what he adds to one of its entries. The file from before each change is in `apps.json.playcaddy.bak`, next to it; a new file takes the place of the
old one only when it is whole. If the file is not understood, nothing is written. Sunshine reads the list when it starts.

## Limits
- **Windows normally lets only an administrator change that folder.** PlayCaddy does not run as one, and then the plugin says so and
  changes nothing. Think before giving his user permission to write there: Sunshine can start what is in that file as
  administrator, so any program of his could then do the same.
- One game at a time.
- Not run on Windows yet.

## Full access
It is a program of its own, not Lua in the sandbox, because it writes a file of another program. It opens no window, starts nothing and
does not use the network. The app asks him before it runs it the first time.

## Building it (on his Windows PC)
The app starts `dist/sunshine-worker.exe`, which is not in the repository. With Python 3.12 from python.org, in PowerShell:

```powershell
cd plugins\sunshine
py -3.12 -m pip install pyinstaller
py -3.12 -m PyInstaller --clean --onefile --console --name sunshine-worker src\main.py
```

It must be `--console`: with `--windowed` it has no way to talk to the app. The app hides the console. To check it, this must print
one line with `"protocol":1`:

```powershell
'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocol":1}}' | dist\sunshine-worker.exe
```

`build\` and `sunshine-worker.spec` can be deleted afterwards.

## Tests
`python3 -B -m unittest discover -s plugins/sunshine/tests` runs the worker as a real program on a file of its own.

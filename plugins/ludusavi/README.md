# Ludusavi

`ludusavi.backup`, in the menu of a game, makes a copy of its saves with the Ludusavi that he already has. The page of the game says how
large the last one is and from which day. He chooses `ludusavi.exe` in the settings of the plugin.

The plugin first asks Ludusavi which of its games this is, by its number in Steam or GOG or else by its title, and goes on only when there
is one answer. A copy counts only when Ludusavi says that every file went well. It uses his own Ludusavi settings for where copies go
and how many stay, never touches the cloud and never updates Ludusavi's list of games.

## Limits
- It does not restore: that writes over his saves, and a button cannot ask him first.
- No copy by itself after playing: the app does not tell plugins that a game has ended.
- Not run on Windows yet.

## Full access
It is a program of its own, not Lua in the sandbox, because it has to start another one. It opens no window, runs only the file
he chose, without a shell, and passes the game's name after `--`. The app asks him before it runs it the first time.

## Building it (on his Windows PC)
The app starts `dist/ludusavi-worker.exe`, which is not in the repository. With Python 3.12 from python.org, in PowerShell:

```powershell
cd plugins\ludusavi
py -3.12 -m pip install pyinstaller
py -3.12 -m PyInstaller --clean --onefile --console --name ludusavi-worker src\main.py
```

It must be `--console`: with `--windowed` it has no way to talk to the app. The app hides the console. To check it, this must print
one line with `"protocol":1`:

```powershell
'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocol":1}}' | dist\ludusavi-worker.exe
```

`build\` and `ludusavi-worker.spec` can be deleted afterwards.

## Tests
`python3 -B -m unittest discover -s plugins/ludusavi/tests` runs the worker as a real program, with another in the place of Ludusavi. What
Ludusavi takes and answers is in its own [commands](https://github.com/mtkennerly/ludusavi/blob/master/docs/cli.md) and
[schema](https://github.com/mtkennerly/ludusavi/blob/master/docs/schema/general-output.yaml).

# Now Playing

Keeps the name of the game he is playing in `now-playing.txt`, in the plugin's own folder, where OBS (a text source that reads
from a file) or a Discord bridge can read it. The file is empty when he is not playing.

- The folder opens from the plugin's card: "Abrir su carpeta".
- A hidden game is never named: the file stays empty.
- If PlayCaddy closes while he plays, the file is emptied when it opens again and the session ends.

## Tests
`scripts/test.sh --plugins` runs `tests/`, with `tests/plugins/app.lua` as a stand-in for the app.

# Now Playing

Meant to keep the name of the game he is playing where OBS or a Discord bridge can read it. It does nothing yet, and its card in
the settings says so.

It needs two things from the app:

- to be told that a game has started and ended, with the game and its session;
- `fs.write`, to replace one small text file in a folder that he chooses.

A game that is hidden must never be named there.

## Tests
`scripts/test.sh --plugins` runs `tests/`, with `tests/plugins/app.lua` as a stand-in for the app.

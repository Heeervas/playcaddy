# Listicles

His ordered lists of games. The lists that came from Playnite's Listicles are there from the start; a new one is a name in the
settings, up to twenty of them. The menu of a game has an option for each list, with a tick when the game is in it: pressing it puts the game in or takes it out.
For a list where the game is not the first there is another to move it one place up. The page of the
game says in which lists it is and where, and the settings show each list with its first ten games.

Until he changes a list from Playnite the plugin reads it from the app. From then on the plugin keeps its own copy, which
another import does not touch. A list with games stays when its name is taken out of the settings.

## Limits
A game moves one place at a time and a list has no notes: the app has no way yet to drag a game or to write on it.

## Tests
`scripts/test.sh --plugins` runs `tests/`, with `tests/plugins/app.lua` and `shelf.lua` as a stand-in for the app. What is common to
the plugins is in the kit: `docs/contracts/plugin-v1.md`, section 5.

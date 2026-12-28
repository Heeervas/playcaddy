# Nexus Mods

`nexus-mods.check` counts the mods of a PC game and, of the ones he follows, those that were updated lately. Nexus Mods names its
pages after the title; the page counts only if its name is the title of the game. It does not know which mods are installed.

The app adds his key (personal, of Nexus Mods) to each request; the plugin only has a word that stands for it.

## Limits
Two requests, three when he follows mods of the game. After an answer 429 it asks nothing until the time that the provider gave, or for a minute.

## Tests
`tests/` has a stand-in for the app with the shapes of `docs/contracts/plugin-v1.md` and invented answers:
`cat src/main.lua tests/test_nexus_mods.lua | lua5.1 -`. The shared lines at the top of `src/main.lua` and of the tests are the same in
the other metadata plugins, since a plugin may not read another's files. Change them in all of them.

# Nexus Mods

`nexus-mods.check` counts the mods of a PC game and, of the ones he follows, those that were updated lately. Nexus Mods names its
pages after the title; a page found that way counts only if its name is the title of the game, or the part before the colon when that
ends in a number. A saved link to the game, or to one of its mods, counts whatever its name. It does not know which mods are installed.

The app adds his key (personal, of Nexus Mods) to each request; the plugin only has a word that stands for it.

## Limits
Two requests, three when he follows mods of the game, and up to three more while it looks for the page. Between two jobs it leaves a second for each request. After an answer 429 it asks nothing until
the time that the provider gave, or for a minute.

## Tests
`scripts/test.sh --plugins` runs `tests/` against invented answers, with `tests/plugins/app.lua` as a stand-in for the app. What is
common to the plugins is in the kit: `docs/contracts/plugin-v1.md`, section 5.

# Twitch links

`twitch-links.add` adds the link to the game's page on Twitch, only after Twitch confirms that it has one with that exact name. A game
that already has the link has no button.

The app adds his key (the client number and secret of a Twitch application) to each request; the plugin only has a word that stands for it.

## Limits
One request. Between two jobs it leaves a tenth of a second for each request. After an answer 429 it asks nothing until
the time that the provider gave, or for a minute.

## Tests
`scripts/test.sh --plugins` runs `tests/` against invented answers, with `tests/plugins/app.lua` as a stand-in for the app. What is
common to the plugins is in the kit: `docs/contracts/plugin-v1.md`, section 5.

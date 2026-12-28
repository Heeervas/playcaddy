# Twitch links

`twitch-links.add` adds the link to the game's page on Twitch, only after Twitch confirms that it has one with that exact name. A game
that already has the link has no button.

The app adds his key (the client number and secret of a Twitch application) to each request; the plugin only has a word that stands for it.

## Limits
One request. After an answer 429 it asks nothing until the time that the provider gave, or for a minute.

## Tests
`tests/` has a stand-in for the app with the shapes of `docs/contracts/plugin-v1.md` and invented answers:
`cat src/main.lua tests/test_twitch_links.lua | lua5.1 -`. The shared lines at the top of `src/main.lua` and of the tests are the same in
the other metadata plugins, since a plugin may not read another's files. Change them in all of them.

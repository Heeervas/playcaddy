# Steam trailers

`steam-trailers.fetch` brings the trailer of a Steam game when the store gives it as one MP4 or WebM file. The store now lists
trailers only in pieces (HLS and DASH), which `media.import` cannot keep, so there is no button: the action says why. Once the app can
put the pieces together, this plugin only needs its `game.context_actions` slot back.

## Limits
One request. After an answer 429 it asks nothing until the time that the provider gave, or for a minute.

## Tests
`tests/` has a stand-in for the app with the shapes of `docs/contracts/plugin-v1.md` and invented answers:
`cat src/main.lua tests/test_steam_trailers.lua | lua5.1 -`. The shared lines at the top of `src/main.lua` and of the tests are the same in
the other metadata plugins, since a plugin may not read another's files. Change them in all of them.

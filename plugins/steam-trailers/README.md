# Steam trailers

`steam-trailers.fetch` brings the trailer of a Steam game when the store gives it as one MP4 or WebM file. The store now lists
trailers only in pieces (HLS and DASH), which `media.import` cannot keep, so there is no button: the action says why. Once the app can
put the pieces together, this plugin only needs its `game.context_actions` slot back.

## Limits
One request. Between two jobs it leaves 1.5 seconds for each request. After an answer 429 it asks nothing until
the time that the provider gave, or for a minute.

## Tests
`scripts/test.sh --plugins` runs `tests/` against invented answers, with `tests/plugins/app.lua` as a stand-in for the app. What is
common to the plugins is in the kit: `docs/contracts/plugin-v1.md`, section 5.

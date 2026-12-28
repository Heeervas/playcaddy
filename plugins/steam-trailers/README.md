# Steam trailers

Brings the short silent clip that Steam shows when the pointer rests on a game: six seconds, 630 × 354, about 1.6 MB, in one
file. It is what PlayCaddy moves in fullscreen when a game is chosen.

- **One game:** "Traer el vídeo corto de Steam" in its menu, for his Steam games and for those of other stores whose links have
  their page in Steam.
- **The whole library:** the button on the card, for the games that have no video of any kind. It works in groups of 8 games, one
  job after another, and goes on by itself when the app is opened again. If it stops for want of the web, another press goes on
  with those that are missing.

The clip that he already has is never replaced. The trailers themselves are not brought: Steam gives them only in pieces (HLS and
DASH), which `media.import` cannot keep.

## Limits
Two requests for each game: the list of its videos and the file. Between two jobs it leaves 1.5 seconds for each list. After an
answer 429 it asks nothing until the time that the provider gave, or for a minute. The address of the clip is the one that the
store's own page uses; it is not in any documentation of Steam.

## Tests
`scripts/test.sh --plugins` runs `tests/` against invented answers, with `tests/plugins/app.lua` as a stand-in for the app. What is
common to the plugins is in the kit: `docs/contracts/plugin-v1.md`, section 5.

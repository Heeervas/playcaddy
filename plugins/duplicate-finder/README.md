# Duplicate Finder

Offline, diagnostic only. It never hides, promotes, groups or launches a game.

**Buscar copias parecidas en la biblioteca** (`duplicate-finder.scan`) compares every title of the
library, hidden and secondary copies included. The settings page shows the last search, how many games
it looked at, and the games with similar copies with the reason for each.

- *mismo título* (`exact`): equal without ASCII case, punctuation, trademark marks and whitespace.
- *otra edición* (`edition`): equal without a trailing GOTY/Game of the Year, Definitive, Remastered
  (with optional Edition) or Director's Cut.
- *otra forma de escribir el número* (`numeral`): I to XVI after the first word equal 1 to 16, except X.

Blank or >256-byte titles are skipped. These are hints, not proof that releases are interchangeable.

## How it works

`games.query` gives 1,000 titles at a time (`fields:["name"]`, `after_id`). Each page is one job, and the
groups found so far wait in the `scan` KV value, so a library of any size stays inside the 10 million
steps of a call. The `report` value (`scanned`, `at`, `clusters` with `title`, `game_ids` and reason
flags) is replaced only when the last page is done. A new search replaces one that is half done.

## Tests

Evaluate `src/main.lua` and `tests/test_duplicate_finder.lua` as one Lua 5.1 chunk:

```sh
cat src/main.lua tests/test_duplicate_finder.lua | lua5.1 -
```

MIT; see [LICENSE](LICENSE).

# Duplicate Finder

Offline, diagnostic only. It never hides, promotes, groups or launches a game.

**Buscar copias parecidas en la biblioteca** (`duplicate-finder.scan`) compares every title of the
library, hidden and secondary copies included. The settings page shows the last search, how many games
it looked at, and the games with similar copies with the reason for each.

- *mismo título* (`exact`): equal without ASCII case, punctuation, trademark marks and whitespace.
- *otra edición* (`edition`): equal without a trailing GOTY/Game of the Year, Definitive, Remastered
  (with optional Edition) or Director's Cut.
- *años distintos* (`apart`): two with exactly the same title whose years are two or more apart. Duplicate Hider does
  not put those together by itself. The ones he still sees apart have a section of their own with both years; one is
  gone from it when he hides a copy or says that they are the same game.
- *otra forma de escribir el número* (`numeral`): I to XVI after the first word equal 1 to 16, except X.

Blank or >256-byte titles are skipped. These are hints, not proof that releases are interchangeable.

## How it works

`games.query` gives 1,000 titles at a time. Each page is one job, and the groups found so far wait for the next one, so
the search stays inside the 10 million steps of a call. The result is `clusters` (`title`, `game_ids` and reason flags)
and `undecided` (`game_ids`), and changes only when the last page is done. `caddy.chain` of the kit keeps the work going from job to job.

## Tests

From the root of the repository: `scripts/test.sh --plugins`.

MIT; see [LICENSE](LICENSE).

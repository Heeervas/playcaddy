# Year in Review

His years, by the sessions that have a date and never by the total time of a game. The lounge has a page for the year with his hours,
his most played games and his months; this adds what is not there:

- on the page of a game, its time in each year and its place among the games of that year. A year without sessions is not there;
- in the settings, for his two latest years: the genres and the stores with most time, and the games whose first session is of that year.
  The oldest year has no such list, because nobody knows what he played before.

Programs do not count, by the same rule as the lounge, nor do hidden games. A game with several genres gives its time to each, so the genres add
up to more than he played. It stores nothing and has no buttons.

## Tests
`scripts/test.sh --plugins` runs `tests/`, with `tests/plugins/app.lua` and `shelf.lua` as a stand-in for the app. What is common to
the plugins is in the kit: `docs/contracts/plugin-v1.md`, section 5.

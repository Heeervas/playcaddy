# Game Relations

Offline. Shows, on the page of a game, the five games of the library that have most in common with it.
**Volver a relacionar los juegos de la biblioteca** (`game-relations.rebuild`) works them all out again.

Each distinct series in common scores 16, developer 8, publisher 4, genre 2 and tag 1. Names compare
without ASCII case and repeated spaces. On a tie the smaller game id goes first. A game is never related
to itself, and one with nothing in common shows no section. Hidden and secondary games neither get nor
become relations: he does not see them in the library either.

## How it works

One call has 10 million steps, so the work is a chain of jobs, about forty for 2,600 games:

1. **Index.** 600 games per job through `games.query`. Terms become numbers (`terms`, `marks`) and each
   page leaves its games and their terms in `ids:<n>` and `refs:<n>`.
2. **Score.** Each job reads the index and scores games until its steps are nearly spent. Terms go from
   the rarest to the most common; once five games have more points than the remaining terms could give,
   only those already seen are looked at. The result is exact, not an estimate.
3. `related:<id / 16>` keeps the neighbours of 16 ids. The last job shows the new result and deletes the index.

Past some 5,000 visible games the index alone takes most of a call, and the plugin says so and stops.

The earlier relations stay whole until the new ones are complete. See the block `chain` in the source.

## Tests

Evaluate `src/main.lua` and `tests/test_game_relations.lua` as one Lua 5.1 chunk:

```sh
cat src/main.lua tests/test_game_relations.lua | lua5.1 -
```

MIT; see [LICENSE](LICENSE).

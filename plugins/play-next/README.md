# Play Next

Suggests ten games from the library, offline. **Actualizar las sugerencias de Play Next**
(`play-next.refresh`) works them out again; the fullscreen shelf and the settings page show the last ones.

Hidden, secondary and completed games are left out, and so are those with two hours or more.
Each of the others scores:

- up to 20 points for its strongest genre, 20 for its developer and 20 for its tag, in proportion to the
  time he has played that term against the most played one;
- up to 20 for each rating (`critic_score`, `community_score`, 0 to 100);
- 5 when he has not started it.

Scores are kept in tenths. On a tie the smaller game id goes first.

## How it works

The library is read twice through `games.query`, 600 games per page and one page per job: first the taste,
then the scores. What is known so far waits for the next job, so any library stays inside the 10 million
steps of a call, and the suggestions change only when the last page is done. See the block `chain` in the source.

Only the ids are kept. The ten games are read when they are shown, and one that he has hidden, removed, finished or
played for two hours since then is left out.

## Tests

Evaluate `src/main.lua` and `tests/test_play_next.lua` as one Lua 5.1 chunk:

```sh
cat src/main.lua tests/test_play_next.lua | lua5.1 -
```

MIT; see [LICENSE](LICENSE).

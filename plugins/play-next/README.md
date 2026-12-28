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
then the scores. What is known so far waits in the `work` KV value, so any library stays inside the
10 million steps of a call. `picks` is replaced only when the last page is done, and a new round replaces
one that is half done.

## Tests

Evaluate `src/main.lua` and `tests/test_play_next.lua` as one Lua 5.1 chunk:

```sh
cat src/main.lua tests/test_play_next.lua | lua5.1 -
```

MIT; see [LICENSE](LICENSE).

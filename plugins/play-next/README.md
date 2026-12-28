# Play Next

Suggests ten games from the library, offline. **Actualizar las sugerencias**
(`play-next.refresh`) works them out again; the fullscreen shelf and the settings page show the last ones.

Hidden, secondary and completed games are left out, and so are those with two hours or more.
Each of the others scores:

- up to 20 points for its strongest genre, 20 for its developer and 20 for its tag, in proportion to the
  time he has played that term against the most played one;
- up to 20 for each rating (`critic_score`, `community_score`, 0 to 100);
- 5 when he has not started it.

Scores are kept in tenths. On a tie the smaller game id goes first. Of the sixty best, the ten are chosen with one of
each series and two of each developer at most; places that this leaves free go to the best of the rest.

## How it works

The library is read twice through `games.query`, 600 games per page and one page per job: first the taste,
then the scores. What is known so far waits for the next job, so any library stays inside the 10 million
steps of a call, and the suggestions change only when the last page is done. `caddy.chain` of the kit keeps the work going from job to job.

Only the ids are kept. The ten games are read when they are shown, and one that he has hidden, removed, finished or
played for two hours since then is left out.

## Tests

From the root of the repository: `scripts/test.sh --plugins`.

MIT; see [LICENSE](LICENSE).

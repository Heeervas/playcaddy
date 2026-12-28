# Duplicate Hider

Offline. Groups the copies of the same game in several stores, so that the library can show only one. It
hides, deletes and changes no game: it proposes groups through `duplicates.propose`.

## Grouping

`library.sync` and **Agrupar las copias de toda la biblioteca** (`duplicates.recompute`) read the library 1,000 games
per job and group everything in a last job: five for 3,400 games. `caddy.chain` of the kit keeps the work going from job to job.

Titles compare without ASCII case, trademarks, punctuation and repeated spaces, and with Roman numerals as
numbers (I to XVI after the first word, except X: Mega Man X is not Mega Man 10). Editions and subtitles count.

The same title is not always the same game, so the years decide which copies go together by themselves:

- equal or one apart, or not known: together. A year outside 1950 to 2100 is a placeholder and not known;
- two or more apart: never, and he sees both. With 2009, 2009 and 2025 there is a group of two and one game alone;
- all of them hidden by him: no group, there is nothing to show;
- a copy without a year stays alone when there are two games of that title, because it could be either.

He has the last word: what he said goes before the years, and a no before a yes. It is kept in `said` as pairs of ids: **Es el mismo juego que el de 2018 (Steam)**, and
taking off the tick of **Es el mismo juego que la otra copia**. The app finds copies by the letters of a title, so the ones that only differ in
a Roman number are taken from `apart`, which the last round left. `made` has the groups of this plugin. A round that has read the whole library undoes those that are no longer
there, with a `duplicates.propose` without members; one that has not undoes none.

The copy shown is the first by:

1. Not hidden by him. A hidden copy in front would take the game out of the library.
2. Chosen by him with a button. The choices are kept in `choices`, so grouping again does not undo them.
3. Installed.
4. Store: Steam, GOG, Epic, EA, Ubisoft, Battle.net, Xbox, PlayStation, Xbox Cloud, Amazon, Oculus, none.
5. Playtime, favourite, smaller id.

## On a game with copies

- `game.badges`: its stores, the one on show in colour.
- `details.game-relations`: each copy, installed or not, and which is shown.
- `game.context_actions`: **Jugar la copia** for other copies that are installed (`duplicates.play.<n>`)
  and **Mostrar en la biblioteca la copia** for those that are neither hidden nor on show already
  (`duplicates.show.<n>`). A click only brings back an id written in the manifest, so `<n>` is the place of
  the copy by id, up to 8, and the copies are read again on each click. **Es el mismo juego que** another of that title
  (`duplicates.same.<n>`) and, on a grouped game, taking off the tick of **Es el mismo juego que la otra copia** (`duplicates.split`) group everything again.
  The button that only groups is on games with nothing to decide that are not grouped yet.

## Tests

From the root of the repository: `scripts/test.sh --plugins`.

MIT; see [LICENSE](LICENSE).

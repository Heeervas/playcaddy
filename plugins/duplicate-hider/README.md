# Duplicate Hider

Offline. Groups the copies of the same game in several stores, so that the library can show only one. It
hides, deletes and changes no game: it proposes groups through `duplicates.propose`.

## Grouping

`library.sync` and **Agrupar las copias de toda la biblioteca** (`duplicates.recompute`) read the library
1,000 games per job, leave each page in `page:<n>` and group everything in a last job: five for 3,400 games.
A new round replaces one that is half done.

Titles compare without ASCII case, trademarks, punctuation and repeated spaces, and with Roman numerals as
numbers (I to XVI after the first word, except X: Mega Man X is not Mega Man 10). Editions and subtitles
count. An equal title is a guess, not proof that two releases are the same.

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
  the copy by id, up to 8, and the copies are read again on each click. The button that groups everything is
  only on games that are not grouped yet.

## Tests

Evaluate `src/main.lua` and `tests/test_duplicate_hider.lua` as one Lua 5.1 chunk:

```sh
cat src/main.lua tests/test_duplicate_hider.lua | lua5.1 -
```

MIT; see [LICENSE](LICENSE).

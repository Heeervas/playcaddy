# Ubisoft Connect Library

Finds his Ubisoft Connect games on this PC and opens them. It reads nothing itself: the app tells it (`fs.read`).

## Sync

`library.sync` and `ubisoft.sync` read:

- `installed.json`, through `fs.read` with the scope `ubisoft`: `[{ "id", "name", "path" }]`, which the app makes from the registry
  (`Uninstall\Uplay Install <id>` and `Ubisoft\Launcher\Installs\<id>`), only with the games whose folder is there;
- the list of his account, when `auth.request` gives a handle for `ubisoft-library`: after he signs in from Settings.

A game is its numeric **launch id**, opened with `uplay://launch/<id>/0`, the id of the imported games. The account names games by
*space* (a UUID) and not always by its number. A space without a number is left out, because it could be a game that is already here.

Records of `games`, `ownedGames` or `products`.

Games go to `games.propose` 50 at a time. Without an account and without games a sync does nothing, which is no
failure. Everything only adds: nothing missing, unreadable
or refused is taken as "not installed". A game without a name is sent alone: it can only complete one that is
already here.

The address of the account list has not been tried with a real account.

## On a game

It looks for its own entry in `game.sources`. `game.badges` shows the store. `game.context_actions` offers
**Jugar en Ubisoft Connect** (`ubisoft.play`), only on a game installed on this PC.

`settings.ubisoft-library` shows how many games there are.

**Not proved yet:** a real Ubisoft Connect on Windows.

## Tests

From the root of the repository: `scripts/test.sh --plugins`. What all the stores share is `caddy.library` of the kit.

See [LICENSE](LICENSE).

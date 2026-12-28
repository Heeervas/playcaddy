# Epic Games Library

Finds his Epic Games games on this PC and opens them. It reads files only through the app (`fs.read`).

## Sync

`library.sync` and `epic.sync` read:

- `*.item` files and `LauncherInstalled.dat` of the Epic launcher, through `fs.read` with the scope `epic`;
- the list of his account, the day `auth.request` gives a handle for `epic-library`. Today it never does: the app has no sign-in for the store.

A game is its **AppName**: what `com.epicgames.launcher://apps/<AppName>?action=launch&silent=true` opens and the id under which
Playnite filed the same games. `CatalogItemId` is another id and is not used. An extra (`MainGameAppName` is another game) and a half install are left out.

A record of the account needs `appName`; its name comes from `title` or `metadata.title`.

Games go to `games.propose` 50 at a time. Without an account and without files a sync does nothing, which is no
failure. Everything only adds: nothing missing, unreadable
or refused is taken as "not installed". A game without a name is sent alone: it can only complete one that is
already here.

**Not proved yet:** reading the real files of the store on Windows. The address of the account list has not been tried with a real account.

## On a game

It looks for its own entry in `game.sources`. `game.badges` shows the store. `game.context_actions` offers
**Jugar en Epic Games** (`epic.play`), only on a game installed on this PC.

`settings.epic-library` shows the last sync and how many games there are.

## Tests

From the root of the repository: `scripts/test.sh --plugins`. What all the stores share is `caddy.library` of the kit.

See [LICENSE](LICENSE).

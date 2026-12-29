# Epic Games Library

Finds his Epic Games games on this PC and opens them. It reads files only through the app (`fs.read`).

## Sync

`library.sync` and `epic.sync` read:

- `*.item` files and `LauncherInstalled.dat` of the Epic launcher, through `fs.read` with the scope `epic`;
- the Windows library of his account when `auth.request` gives a handle for `epic-library`.

A game is its **AppName**: what `com.epicgames.launcher://apps/<AppName>?action=launch&silent=true` opens and the id under which
Playnite filed the same games. An extra (`MainGameAppName` is another game) and a half install are left out.

The account list follows `responseMetadata.nextCursor`. Catalog lookups use up to 25 `catalogItemId` values per namespace
at a time to find titles and filter out add-ons, engine assets and other non-games. Records without a catalog reference
use `title` or `metadata.title`. A repeated cursor, failed request or exhausted budget reports an incomplete sync
without discarding verified games or local installs.

Games go to `games.propose` 50 at a time. Without an account and without files a sync does nothing, which is no
failure. Everything only adds: nothing missing, unreadable
or refused is taken as "not installed". A game without a name is sent alone: it can only complete one that is
already here.

**Not proved yet:** reading the real files of the store on Windows. The address of the account list has not been tried with a real account.

## On a game

It looks for its own entry in `game.sources`. `game.badges` shows the store. `game.context_actions` offers
**Jugar en Epic Games** (`epic.play`), only on a game installed on this PC.

`settings.epic-library` shows the last sync and how many games there are.

The read-only `epic.manage` action reports the selected store ID and adapter flags
(`manage_installation`, `dlc`, `cloud_saves`). It grants no process permission and never starts a download.
Core must check the optional legendary worker before offering control; otherwise show **Abrir en Epic**.

## Tests

From the root of the repository: `scripts/test.sh --plugins`. What all the stores share is `caddy.library` of the kit.

See [LICENSE](LICENSE).

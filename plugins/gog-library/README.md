# GOG Library

Finds his GOG games on this PC and opens them. It reads files only through the app (`fs.read`).

## Sync

`library.sync` and `gog.sync` read:

- `goggame-<id>.info` files of installed games, through `fs.read` with the scope `gog`;
- the Galaxy releases for his account when `auth.request` gives a handle for `gog-library`.

A game is its **product id**. The file must be about the id of its name, and one whose `rootGameId` is another is an extra and is left out.

The plugin follows Galaxy’s `next_page_token` and keeps only decimal `external_id`s on the `gog` platform, not games
from linked stores. It reads release pages first, then looks up missing titles in the GOG product catalog. It caches
public titles by product ID so later syncs can pick up where the title budget ran out. Pages and products share a
limit of 100 HTTP calls and 4,000,000 response bytes per sync, with at most 900,000 bytes per request.
A product lookup returning HTTP 404 skips that product and leaves achievement sync available for other games.
A failed release page, repeated cursor, other request error or unresolved title leaves the sync incomplete
without discarding the games it could name or the local scan.

Games go to `games.propose` 50 at a time. Without an account and without files a sync does nothing, which is no
failure. Everything only adds: nothing missing, unreadable
or refused is taken as "not installed". A game without a name is sent alone: it can only complete one that is
already here.

**Not proved yet:** reading the real files of the store on Windows. The address of the account list has not been tried with a real account.

## On a game

It looks for its own entry in `game.sources`. `game.badges` shows the store. `game.context_actions` offers
**Abrir en GOG Galaxy** (`gog.play`) on any GOG game: Galaxy has no address that starts a game, only `goggalaxy://openGameView/<id>`, its page.

`settings.gog-library` shows the last sync and how many games there are.

The read-only `gog.manage` action reports the selected store ID and adapter flags
(`manage_installation`, `dlc`, `cloud_saves`). It grants no process permission and never starts a download.
Core must check the optional gogdl worker before offering control; otherwise show **Abrir en GOG**.

## Tests

From the root of the repository: `scripts/test.sh --plugins`. What all the stores share is `caddy.library` of the kit.

See [LICENSE](LICENSE).

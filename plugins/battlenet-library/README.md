# Battle.net Library

Finds his Battle.net games on this PC and opens them. It reads nothing itself: the app tells it (`fs.read`).

## Sync

`library.sync` and `battlenet.sync` read:

- `installed.json`, through `fs.read` with the scope `battlenet`: `[{ "id", "name", "path" }]`, which the app makes from
  `product.db` of the Battle.net agent and from what Windows can uninstall, only with the games whose folder is there;
- the list of his account, when `auth.request` gives a handle for `battlenet-library`: after he signs in from Settings.

A game is the **code** that `battlenet://<code>` opens, whatever its case. Battle.net installs a product under another id
(`fenris` is `Fen`), sometimes with a language at its end (`s2_engb`); an id without a known code, such as that of a test
version, is skipped. From the account, the plugin maps `gameAccounts[].titleId` from
`/api/games-and-subs` to known product codes. Multiple accounts for one product give one game. Only the code and title
are proposed, never account numbers or license keys. Unknown IDs are skipped. A login page or a response without a
`gameAccounts` array is a failed sync, not an empty library.

Games go to `games.propose` 50 at a time. Without an account and without games a sync does nothing, which is no
failure. Everything only adds: nothing missing, unreadable
or refused is taken as "not installed". A game without a name is sent alone: it can only complete one that is
already here.

The address of the account list has not been tried with a real account.

## On a game

It looks for its own entry in `game.sources`. `game.badges` shows the store. `game.context_actions` offers
**Jugar en Battle.net** (`battlenet.play`), only on a game installed on this PC with a known code.

`settings.battlenet-library` shows how many games there are.

**Not proved yet:** a real Battle.net on Windows.

## Tests

From the root of the repository: `scripts/test.sh --plugins`. What all the stores share is `caddy.library` of the kit.

See [LICENSE](LICENSE).

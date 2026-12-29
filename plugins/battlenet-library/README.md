# Battle.net Library

Opens his Battle.net games. Their files on this PC are not text, so only his account can say which ones he has.

## Sync

`library.sync` and `battlenet.sync` read:

- the list of his account, when `auth.request` gives a handle for `battlenet-library`: after he signs in from Settings.

A game is the **code** that `battlenet://<code>` opens, whatever its case. The plugin maps `gameAccounts[].titleId` from
`/api/games-and-subs` to known product codes. Multiple accounts for one product give one game. Only the code and title
are proposed, never account numbers or license keys. Unknown IDs are skipped. A login page or a response without a
`gameAccounts` array is a failed sync, not an empty library.

Games go to `games.propose` 50 at a time. Without an account and without files a sync does nothing, which is no
failure. Everything only adds: nothing missing, unreadable
or refused is taken as "not installed". A game without a name is sent alone: it can only complete one that is
already here.

The address of the account list has not been tried with a real account.

## On a game

It looks for its own entry in `game.sources`. `game.badges` shows the store. `game.context_actions` offers
**Jugar en Battle.net** (`battlenet.play`), only on a game installed on this PC with a known code.

`settings.battlenet-library` shows how many games there are.

The app does not ask it for a sync yet (`library.sync_requested` is not in the manifest), so its card has no button for it.

## Tests

From the root of the repository: `scripts/test.sh --plugins`. What all the stores share is `caddy.library` of the kit.

See [LICENSE](LICENSE).

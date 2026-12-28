# Battle.net Library

Opens his Battle.net games. It cannot bring any yet: their files on this PC are not text, and the app has no sign-in for this store.

## Sync

`library.sync` and `battlenet.sync` read:

- the list of his account, the day `auth.request` gives a handle for `battlenet-library`. Today it never does: the app has no sign-in for the store.

A game is the **code** that `battlenet://<code>` opens, whatever its case. The known codes are in `codes`; another one is neither added
nor offered, because the other files of Battle.net use other names for some games that may already be here.

Records of `games`, `gameAccounts` or `products` with a known code.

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

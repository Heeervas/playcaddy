# Battle.net Library

Finds his Battle.net games on this PC and in his account, and opens them. It reads files, the web and his session
only through the app (`fs.read`, `http.request`, `auth.request`); it never sees a password or a token.

## Sync

`library.sync` and `battlenet.sync` read:

- `Agent/*.json`, or `product.db` exported as `code|name|path` lines (the binary database cannot be read), through `fs.read` with the scope `battlenet`;
- the list of his account, when `auth.request` gives a handle for `battlenet-library`.

A game is the **code** that `battlenet://<code>` opens, whatever its case. The known codes are in `codes`; another one is neither added
nor offered, because the other files of Battle.net use other names for some games that may already be here.

Records of `games`, `gameAccounts` or `products` with a known code.

Games go to `games.propose` 50 at a time. Without an account and without files a sync does nothing, which is no
failure; pressed by him, it says to connect the account first. Everything only adds: nothing missing, unreadable
or refused is taken as "not installed". A game without a name is sent alone: it can only complete one that is
already here.

**Not possible yet:** the app answers neither `fs.read`, `auth.request` nor `launch.request`, so the shape of an
`fs.read` answer (`{"files":[{"path","content"}]}`) and of a launch (`game_id`, `action_type`, `path`) is
what this plugin expects, not a tested one. The address of the account list has not been tried with a real account.

## On a game

It looks for its own entry in `game.sources`. `game.badges` shows the store. `game.context_actions` offers
**Jugar en Battle.net** (`battlenet.play`), only on a game installed on this PC with a known code.

`settings.battlenet-library` shows whether the account is connected, the last sync and how many games there are.

The app does not ask it for a sync yet (`library.sync_requested` is not in the manifest), because it has nothing to bring: nothing is read from this PC yet, and the card says so.

## Tests

From the root of the repository: `scripts/test.sh --plugins`. What all the stores share is `caddy.library` of the kit.

See [LICENSE](LICENSE).

# EA Library

Finds his EA games on this PC and opens them. It reads files only through the app (`fs.read`).

## Sync

`library.sync` and `ea.sync` read:

- `installed.json`, through `fs.read` with the scope `ea`: what the app takes from `<game>\__Installer\installerdata.xml` of each
  game (`offerId`, `contentIDs`, `displayName`, `installLocation` and the folder, `path`). Those files reach 65 KB each, so all
  of them would not fit in one answer. The plugin also reads `installerdata.xml`, up to 256 KB, and `install.json` by themselves.
  The offer comes from `offerId` or is the first one in `contentIDs`, whose others are editions; a file with only other
  numbers adds nothing;
- the list of his account, the day `auth.request` gives a handle for `ea-library`. Today it never does: the app has no sign-in for the store.

A game is its **offer id**, opened with `origin2://game/launch/?offerIds=<id>`. The XML reader takes only the few tags it needs:
no DTD, no entities, and a file with two offer ids is refused.

Only entitlements that are `ACTIVE` or say nothing, by `offerId`.

Games go to `games.propose` 50 at a time. Without an account and without files a sync does nothing, which is no
failure. Everything only adds: nothing missing, unreadable
or refused is taken as "not installed". A game without a name is sent alone: it can only complete one that is
already here.

**Not proved yet:** reading the real files of the store on Windows. The address of the account list has not been tried with a real account.

## On a game

It looks for its own entry in `game.sources`. `game.badges` shows the store. `game.context_actions` offers
**Jugar en EA App** (`ea.play`), only on a game installed on this PC.

`settings.ea-library` shows the last sync and how many games there are.

## Tests

From the root of the repository: `scripts/test.sh --plugins`. What all the stores share is `caddy.library` of the kit.

See [LICENSE](LICENSE).

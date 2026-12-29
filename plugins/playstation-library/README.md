# PlayStation Library

Brings the games of his PlayStation account with their hours, last day and cover. It sees his session only as a
handle that the app gives (`auth.request`) and adds to `http.request`.

## Sync

`library.sync` and `playstation.sync` read every page (100 at a time) of two lists:

- **Played games** (`gamelist/v2`): PS4 and native PS5 games by `titleId` (`CUSA12345_00`), with hours, last day and console.
- **Trophies** (`trophy/v1`): the id is `npCommunicationId` (`NPWR12345_00`). It only adds games of PS3 and Vita,
  which are in no other list. To match trophies to played games, the plugin looks up missing links in groups of
  five `npTitleIds`. Unmatched PS4 and PS5 trophies never create a second game.

Titles are never compared: two versions of a game share it. Nothing is ever said to be installed or not. Without
an account a sync does nothing. Both lists follow `nextOffset` and check `totalItemCount` when supplied. A stalled offset,
changing total, failed lookup or exhausted request or byte budget reports a partial sync and keeps what came.

**Not proved yet:** these mobile endpoints have not been tested with a real account. They do not list purchases.

## On a game

**Traer las horas y la portada** (`playstation.refresh`) writes only that game and brings its cover, and
says so when the cover could not be brought.
It is offered on PlayStation games once an account has been connected. `game.badges` shows the store, and
`settings.playstation-library` the account, the last sync and how many games there are.

The app does not ask it for a sync yet (`library.sync_requested` is not in the manifest), because it has nothing to bring until he can sign in. Its card has no button for it and says why.

## Tests

From the root of the repository: `scripts/test.sh --plugins`. What all the stores share is `caddy.library` of the kit.

See [LICENSE](LICENSE).

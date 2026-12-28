# PlayStation Library

Brings the games of his PlayStation account with their hours, last day and cover. It sees his session only as a
handle that the app gives (`auth.request`) and adds to `http.request`.

## Sync

`library.sync` and `playstation.sync` read every page (100 at a time) of two lists:

- **Played games** (`gamelist/v2`): the id is `titleId` (`CUSA12345_00`), with hours, last day and console.
- **Trophies** (`trophy/v1`): the id is `npCommunicationId` (`NPWR12345_00`). It only adds games of PS3 and Vita,
  which are in no other list. The trophies of a PS4 or PS5 game do not say which game of the first list they are:
  they complete it when that list names them and are left out otherwise, or the game would be there twice.

Titles are never compared: two versions of a game share it. Nothing is ever said to be installed or not. Without
an account a sync does nothing; pressed by him, it says to connect the account first. A list is finished
only when as many different games came as PlayStation announced (`totalItemCount`). A page without a new one or with
another total ends it. Otherwise what came is kept and he reads how many
of his games that was. One call has steps for some 200 games with their trophies, without the parts of an answer that
are not used, which are cut out before reading it.

**Not possible yet:** the app has no PlayStation sign-in, so none of this has been tried with a real account.

## On a game

**Traer las horas y la carátula** (`playstation.refresh`) writes only that game and brings its cover, and
says so when the cover could not be brought.
It is offered on PlayStation games once an account has been connected. `game.badges` shows the store, and
`settings.playstation-library` the account, the last sync and how many games there are.

The app does not ask it for a sync yet (`library.sync_requested` is not in the manifest), because it has nothing to bring until his account can be connected.

## Tests

From the root of the repository: `scripts/test.sh --plugins`. What all the stores share is `caddy.library` of the kit.

See [LICENSE](LICENSE).

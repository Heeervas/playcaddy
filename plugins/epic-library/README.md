# Epic Games Library

Finds his Epic Games games on this PC and in his account, and opens them. It reads files, the web and his session
only through the app (`fs.read`, `http.request`, `auth.request`); it never sees a password or a token.

## Sync

`library.sync` and `epic.sync` read:

- `*.item` files and `LauncherInstalled.dat` of the Epic launcher, through `fs.read` with the scope `epic`;
- the list of his account, when `auth.request` gives a handle for `epic-library`.

A game is its **AppName**: what `com.epicgames.launcher://apps/<AppName>?action=launch&silent=true` opens and the id under which
Playnite filed the same games. `CatalogItemId` is another id and is not used. An extra (`MainGameAppName` is another game) and a half install are left out.

A record of the account needs `appName`; its name comes from `title` or `metadata.title`.

Games go to `games.propose` 50 at a time. Without an account and without files a sync does nothing, which is no
failure; pressed by him, it says to connect the account first. Everything only adds: nothing missing, unreadable
or refused is taken as "not installed". A game without a name is sent alone: it can only complete one that is
already here.

**Not possible yet:** the app answers neither `fs.read`, `auth.request` nor `launch.request`, so the shape of an
`fs.read` answer (`{"files":[{"path","content"}]}`) and of a launch (`game_id`, `action_type`, `path`) is
what this plugin expects, not a tested one. The address of the account list has not been tried with a real account.

## On a game

It looks for its own entry in `game.sources`. `game.badges` shows the store. `game.context_actions` offers
**Jugar en Epic Games** (`epic.play`), only on a game installed on this PC.

`settings.epic-library` shows whether the account is connected, the last sync and how many games there are.

## Tests

Evaluate `src/main.lua` and `tests/test_epic_library.lua` as one Lua 5.1 chunk:

```sh
cat src/main.lua tests/test_epic_library.lua | lua5.1 -
```

See [LICENSE](LICENSE).

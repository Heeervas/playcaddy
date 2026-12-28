# GOG Library

Finds his GOG games on this PC and in his account, and opens them. It reads files, the web and his session
only through the app (`fs.read`, `http.request`, `auth.request`); it never sees a password or a token.

## Sync

`library.sync` and `gog.sync` read:

- `goggame-<id>.info` files of installed games, through `fs.read` with the scope `gog`;
- the list of his account, when `auth.request` gives a handle for `gog-library`.

A game is its **product id**. The file must be about the id of its name, and one whose `rootGameId` is another is an extra and is left out.

Every page of `getFilteredProducts`, up to `totalPages`. One call has steps to read some 300 games; when a page
fails, brings no new game, has another total or does not fit, or fewer different games came than GOG announced, the games that came are kept and he reads how many of his games that was.

Games go to `games.propose` 50 at a time. Without an account and without files a sync does nothing, which is no
failure; pressed by him, it says to connect the account first. Everything only adds: nothing missing, unreadable
or refused is taken as "not installed". A game without a name is sent alone: it can only complete one that is
already here.

**Not possible yet:** the app answers neither `fs.read`, `auth.request` nor `launch.request`, so the shape of an
`fs.read` answer (`{"files":[{"path","content"}]}`) and of a launch (`game_id`, `action_type`, `path`) is
what this plugin expects, not a tested one. The address of the account list has not been tried with a real account.

## On a game

It looks for its own entry in `game.sources`. `game.badges` shows the store. `game.context_actions` offers
**Abrir en GOG Galaxy** (`gog.play`) on any GOG game: Galaxy has no address that starts a game, only `goggalaxy://openGameView/<id>`, its page.

`settings.gog-library` shows whether the account is connected, the last sync and how many games there are.

## Tests

Evaluate `src/main.lua` and `tests/test_gog_library.lua` as one Lua 5.1 chunk:

```sh
cat src/main.lua tests/test_gog_library.lua | lua5.1 -
```

See [LICENSE](LICENSE).

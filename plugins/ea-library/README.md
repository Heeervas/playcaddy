# EA Library

Finds his EA games on this PC and in his account, and opens them. It reads files, the web and his session
only through the app (`fs.read`, `http.request`, `auth.request`); it never sees a password or a token.

## Sync

`library.sync` and `ea.sync` read:

- `<game>\__Installer\installerdata.xml` and `install.json` of the EA App, through `fs.read` with the scope `ea`. The
  offer comes from `offerId` or from the only one in `contentIDs`; a file with only other numbers adds nothing;
- the list of his account, when `auth.request` gives a handle for `ea-library`.

A game is its **offer id**, opened with `origin2://game/launch/?offerIds=<id>`. The XML reader takes only the few tags it needs:
no DTD, no entities, and a file with two offer ids is refused.

Only entitlements that are `ACTIVE` or say nothing, by `offerId`.

Games go to `games.propose` 50 at a time. Without an account and without files a sync does nothing, which is no
failure; pressed by him, it says to connect the account first. Everything only adds: nothing missing, unreadable
or refused is taken as "not installed". A game without a name is sent alone: it can only complete one that is
already here.

**Not possible yet:** the app answers neither `fs.read`, `auth.request` nor `launch.request`, so the shape of an
`fs.read` answer (`{"files":[{"path","content"}]}`) and of a launch (`game_id`, `action_type`, `path`) is
what this plugin expects, not a tested one. The address of the account list has not been tried with a real account.

## On a game

It looks for its own entry in `game.sources`. `game.badges` shows the store. `game.context_actions` offers
**Jugar en EA App** (`ea.play`), only on a game installed on this PC.

`settings.ea-library` shows whether the account is connected, the last sync and how many games there are.

## Tests

Evaluate `src/main.lua` and `tests/test_ea_library.lua` as one Lua 5.1 chunk:

```sh
cat src/main.lua tests/test_ea_library.lua | lua5.1 -
```

See [LICENSE](LICENSE).

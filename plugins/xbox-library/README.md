# Xbox Library

Finds his Xbox and PC Game Pass games on this PC and adds what he played with his account. It reads nothing itself: the app
tells it (`fs.read`).

## Sync

`library.sync`, which the app asks for with its button **Actualizar la biblioteca** and once a day, and `xbox.sync` read:

- `installed.json`, through `fs.read` with the scope `xbox`: `[{ "family", "title", "path" }]`. The app makes it from the
  `AppxManifest.xml` and the `MicrosoftGame.config` of each game in the Xbox folders of each drive: the ones in `.GamingRoot` and
  `XboxGames`;
- the history of his account (TitleHub), when `auth.request` gives a handle for `xbox-library`: after he signs in from Settings.

A game is its **package family name** (`Publisher.Name_8wekyb3d8bbwe`), the id under which Playnite filed the Xbox games. The app
computes it from the name and the publisher of the package, as Windows does. Several titles of one family are one game.

History adds only rows with a valid family. When present, `type` must be `Game` and `devices` must include `PC`. The latest time
becomes `last_activity`, and a Game Pass title gets that mark. History never says what is installed or purchased.

Games go to `games.propose` 50 at a time. Everything only adds: nothing missing, unreadable or refused is taken as "not installed".
A game without a name is sent alone: it can only complete one that is already here.

**Left for later:** minutes played and achievements, which an external program brought before, and the packages that only Windows
can list (WinRT), such as a game in `WindowsApps` outside the Xbox folders. **Not proved yet:** real Xbox folders on Windows and a
real history.

## On a game

`game.badges` shows the store, only on games that have this store among their `sources`. The app itself opens a game of Xbox by its
family, so there is no button here. `settings.xbox-library` shows the last sync and how many games there are.

## Tests

From the root of the repository: `scripts/test.sh --plugins`. What all the stores share is `caddy.library` of the kit.

See [LICENSE](LICENSE).

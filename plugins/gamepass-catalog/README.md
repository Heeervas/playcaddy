# PC Game Pass Catalog

Marks the games of his library that are in PC Game Pass now. It says what the subscription includes, **not** what he
owns or has installed, and it never adds or changes a game. No account.

## Catalog

`library.sync` and **Actualizar el catálogo de Game Pass** (`gamepass-catalog.refresh`) read three public lists of
Microsoft from `https://catalog.gamepass.com/sigls/v2`, for Spain: PC, leaving soon and EA Play. Only when all three
were read does one value, `catalog`, take the place of the last one. The ids of the lists belong to Microsoft and may
change; a list that is empty or has another shape is a failure and the old catalog stays.

## Which games it can mark

The lists name a game by its 12-character product. Of the games Playnite imported only those of the cloud library
carry it (`XCloudGame__<product>`). The ones of the Xbox library carry their package name, which the lists do not
have, so they get no mark. Titles are never compared: they would mark other editions.

`game.badges` and `details.details` show a marked game, and `settings.gamepass-catalog` when the catalog was read and
how many games it has.

## Tests

Evaluate `src/main.lua` and `tests/test_gamepass_catalog.lua` as one Lua 5.1 chunk:

```sh
cat src/main.lua tests/test_gamepass_catalog.lua | lua5.1 -
```

MIT; see [LICENSE](LICENSE).

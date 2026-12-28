# ScreenScraper metadata

`screenscraper-metadata.refresh` completes a game from ScreenScraper, in Spanish when it can: description, first date, genres,
studio and publisher. Its pictures come from addresses that carry the account, so they are never brought.

The app adds his key (his account, and the developer account that ScreenScraper asks of every program) to each request; the plugin only has a word that stands for it.

## Which game it is
The library has no file of the game to identify it by. Otherwise it searches the title: only the same title counts (without case, accents, spaces and signs), of the same
platform and at most a year apart when both sides say them. If more than one is left, it says so and changes nothing.
A link that leads to a game with another title changes nothing either.

## What it changes
Texts, the date and the critics' score follow the provider when he presses the button. Lists (genres, studio, publisher,
features, series) and pictures only fill what the game does not have, because every provider has its own words and he chose
his pictures. The app keeps whatever he wrote by hand. A date is never replaced by a less precise one.

## Limits
One request. After an answer 429 it asks nothing until the time that the provider gave, or for a minute.

## Tests
`tests/` has a stand-in for the app with the shapes of `docs/contracts/plugin-v1.md` and invented answers:
`cat src/main.lua tests/test_screenscraper_metadata.lua | lua5.1 -`. The shared lines at the top of `src/main.lua` and of the tests are the same in
the other metadata plugins, since a plugin may not read another's files. Change them in all of them.

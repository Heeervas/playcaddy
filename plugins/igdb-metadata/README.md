# IGDB metadata

`igdb-metadata.refresh` completes a game from IGDB: summary, date, both scores, genres, series, studio, publisher, link, cover
and background.

The app adds his key (the client number and secret of a Twitch application) to each request; the plugin only has a word that stands for it.

## Which game it is
The page in its only IGDB link. Otherwise it searches the title: only the same title counts (without case, accents, spaces and signs), of the same
platform and at most a year apart when both sides say them. If more than one is left, it says so and changes nothing.
A link that leads to a game with another title changes nothing either.

## What it changes
Texts, the date and the critics' score follow the provider when he presses the button. Lists (genres, studio, publisher,
features, series) and pictures only fill what the game does not have, because every provider has its own words and he chose
his pictures. The app keeps whatever he wrote by hand. A date is never replaced by a less precise one.

## Limits
One request, a `POST` with the query as text. After an answer 429 it asks nothing until the time that the provider gave, or for a minute.

## Tests
`tests/` has a stand-in for the app with the shapes of `docs/contracts/plugin-v1.md` and invented answers:
`cat src/main.lua tests/test_igdb_metadata.lua | lua5.1 -`. The shared lines at the top of `src/main.lua` and of the tests are the same in
the other metadata plugins, since a plugin may not read another's files. Change them in all of them.

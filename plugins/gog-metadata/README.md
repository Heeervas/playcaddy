# GOG metadata

`gog-metadata.refresh` completes a game from GOG: description, date, link and background from its product page; studio,
publisher and genres from the catalogue, when it lists the game. It needs no key.

`gog-metadata.dlc` compares the public DLC listing to the last successful check, not to the DLC you own.
This action requires a GOG library ID. It runs only on request, never during metadata or artwork refresh.
The first check starts a new baseline; other plugins’ private caches are not read.

## Which game it is
The product number that `gog-library` gave, or the one in its only GOGDB link.
A saved link says which game it is, whatever its title, year or platform. A title search also checks that the
platforms overlap and the release dates are at most five years apart when both sides supply them.
Case, accents, spaces, signs and the name of an edition (such as "Gold Edition" or "GOTY") do not matter; a number, a remaster or a
remake is another game. If more than one is left, it says so and changes nothing. For an owned copy, the store ID is enough.

## What it changes
Texts, the date and the critics' score follow the provider when he presses the button. Lists (genres, studio, publisher,
features, series) and pictures only fill what the game does not have, because every provider has its own words and he chose
his pictures. The app keeps whatever he wrote by hand. A date is never replaced by a less precise one.

## Limits
Two requests at most. Between two jobs it leaves a second for each request. After an answer 429 it asks nothing until
the time that the provider gave, or for a minute.

## Tests
`scripts/test.sh --plugins` runs `tests/` against invented answers, with `tests/plugins/app.lua` as a stand-in for the app. What is
common to the plugins is in the kit: `docs/contracts/plugin-v1.md`, section 5.

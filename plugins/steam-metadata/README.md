# Steam Store metadata

`steam-metadata.refresh` completes a game from the public record of the Steam store: description, date, critics' score, studio,
publisher, genres, features, link and background. It needs no key.

`steam-metadata.reviews` requests the public Steam review summary and caches up to three excerpts for the game page.
`steam-metadata.dlc` compares the public DLC listing to the last successful check, not to the DLC you own.
These actions require a Steam library ID. They run only on request, never during metadata or artwork refresh.
The first check starts a new baseline; other plugins’ private caches are not read.

## Which game it is
The app number that `steam-library` gave, or the one in its only Steam link.
A saved link says which game it is, whatever its title, year or platform. A title search also checks that the
platforms overlap and the release dates are at most five years apart when both sides supply them.
Case, accents, spaces, signs and the name of an edition (such as "Gold Edition" or "GOTY") do not matter; a number, a remaster or a
remake is another game. If more than one is left, it says so and changes nothing. For an owned copy, the store ID is enough.

## What it changes
Texts, the date and the critics' score follow the provider when he presses the button. Lists (genres, studio, publisher,
features, series) and pictures only fill what the game does not have, because every provider has its own words and he chose
his pictures. The app keeps whatever he wrote by hand. A date is never replaced by a less precise one.

## Limits
One request, two when it has to search. Between two jobs it leaves 1.5 seconds for each request. After an answer 429 it asks nothing until
the time that the provider gave, or for a minute.

## Tests
`scripts/test.sh --plugins` runs `tests/` against invented answers, with `tests/plugins/app.lua` as a stand-in for the app. What is
common to the plugins is in the kit: `docs/contracts/plugin-v1.md`, section 5.

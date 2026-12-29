# MobyGames metadata

`mobygames-metadata.refresh` completes a game from the MobyGames API v1: description, first date, basic genres, players' score,
link and cover.

The app adds his key (of MobyGames) to each request; the plugin only has a word that stands for it.

## Which game it is
The number in its only MobyGames link.
Otherwise it searches the title: only the same title counts, of the same platform and at most a year apart when both sides say them.
Case, accents, spaces, signs and the name of an edition (such as "Gold Edition" or "GOTY") do not matter; a number, a remaster or a
remake is another game. If more than one is left, it says so and changes nothing. The record that it reads in the end has to be of
the same game too, also when a link led to it.

## What it changes
Texts, the date and the critics' score follow the provider when he presses the button. Lists (genres, studio, publisher,
features, series) and pictures only fill what the game does not have, because every provider has its own words and he chose
his pictures. The app keeps whatever he wrote by hand. A date is never replaced by a less precise one.

## Limits
One request. Between two jobs it leaves ten seconds for each request. After an answer 429 it asks nothing until
the time that the provider gave, or for a minute.

## Tests
`scripts/test.sh --plugins` runs `tests/` against invented answers, with `tests/plugins/app.lua` as a stand-in for the app. What is
common to the plugins is in the kit: `docs/contracts/plugin-v1.md`, section 5.

# LaunchBox metadata

`launchbox-metadata.refresh` completes a game from the LaunchBox Games Database: description, date, studio, publisher, genres,
link, cover, background and logo. The database has no public API, so it reads the search and the page of the game as a browser
does; if the site changes them, it says that there is no such game or leaves out what it does not find.

## Which game it is
The page in its only LaunchBox link. Of the same title on several machines, it takes the first platform that he lists.
Otherwise it searches the title: only the same title counts, of the same platform and at most a year apart when both sides say them.
Case, accents, spaces, signs and the name of an edition (such as "Gold Edition" or "GOTY") do not matter; a number, a remaster or a
remake is another game. If more than one is left, it says so and changes nothing. The record that it reads in the end has to be of
the same game too, also when a link led to it.

## What it changes
Texts, the date and the critics' score follow the provider when he presses the button. Lists (genres, studio, publisher,
features, series) and pictures only fill what the game does not have, because every provider has its own words and he chose
his pictures. The app keeps whatever he wrote by hand. A date is never replaced by a less precise one.

## Limits
Two requests at most, about 650 KB for a search. Between two jobs it leaves two seconds for each request. After an answer 429 it asks nothing until
the time that the provider gave, or for a minute.

## Tests
`scripts/test.sh --plugins` runs `tests/` against invented answers, with `tests/plugins/app.lua` as a stand-in for the app. What is
common to the plugins is in the kit: `docs/contracts/plugin-v1.md`, section 5.

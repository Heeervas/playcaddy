# LaunchBox metadata

`launchbox-metadata.refresh` completes a game from the LaunchBox Games Database: description, date, studio, publisher, genres,
link, cover, background and logo. The database has no public API, so it reads the search and the page of the game as a browser
does; if the site changes them, it says that there is no such game or leaves out what it does not find.

## Which game it is
The page in its only LaunchBox link. Of the same title on several machines, it takes the first platform that he lists. Otherwise it searches the title: only the same title counts (without case, accents, spaces and signs), of the same
platform and at most a year apart when both sides say them. If more than one is left, it says so and changes nothing.
A link that leads to a game with another title changes nothing either.

## What it changes
Texts, the date and the critics' score follow the provider when he presses the button. Lists (genres, studio, publisher,
features, series) and pictures only fill what the game does not have, because every provider has its own words and he chose
his pictures. The app keeps whatever he wrote by hand. A date is never replaced by a less precise one.

## Limits
Two requests at most, about 650 KB for a search. After an answer 429 it asks nothing until the time that the provider gave, or for a minute.

## Tests
`tests/` has a stand-in for the app with the shapes of `docs/contracts/plugin-v1.md` and invented answers:
`cat src/main.lua tests/test_launchbox_metadata.lua | lua5.1 -`. The shared lines at the top of `src/main.lua` and of the tests are the same in
the other metadata plugins, since a plugin may not read another's files. Change them in all of them.

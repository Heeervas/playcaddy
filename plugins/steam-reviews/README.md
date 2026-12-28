# Steam reviews

`steam-reviews.refresh` keeps how many players like a Steam game and three short reviews, for a badge and the game's page. It uses
`IUserReviewsService/GetAppReviews`, which needs no key; the older `/appreviews` address of the store no longer answers. Only a game
of `steam-library` has the button.

## Limits
One request. After an answer 429 it asks nothing until the time that the provider gave, or for a minute.

## Tests
`tests/` has a stand-in for the app with the shapes of `docs/contracts/plugin-v1.md` and invented answers:
`cat src/main.lua tests/test_steam_reviews.lua | lua5.1 -`. The shared lines at the top of `src/main.lua` and of the tests are the same in
the other metadata plugins, since a plugin may not read another's files. Change them in all of them.

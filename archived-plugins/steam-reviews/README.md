# Steam reviews

`steam-reviews.refresh` keeps how many players like a Steam game and three short reviews, for a badge and the game's page. It uses
`IUserReviewsService/GetAppReviews`, which needs no key; the older `/appreviews` address of the store no longer answers. Only a game
of `steam-library` has the button.

## Limits
One request. Between two jobs it leaves a second for each request. After an answer 429 it asks nothing until
the time that the provider gave, or for a minute.

## Tests
`scripts/test.sh --plugins` runs `tests/` against invented answers, with `tests/plugins/app.lua` as a stand-in for the app. What is
common to the plugins is in the kit: `docs/contracts/plugin-v1.md`, section 5.

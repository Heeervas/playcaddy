# Achievements

`success-story.refresh` writes the achievements of a Steam game: Spanish names and texts, pictures, which ones he has, since when
and how rare they are. They go under the provider `successstory` with the keys that Steam gives, as the ones that came from Playnite,
so they are updated and not repeated. An achievement that the answer leaves out stays as it is stored, and an impossible date or
rarity is left out. GOG, Epic and RetroAchievements need an account of his that the app cannot offer yet.

The app adds his key (of the Steam web, with his Steam number) to each request; the plugin only has a word that stands for it.

## Limits
Three requests. Between two jobs it leaves a second for each request. After an answer 429 it asks nothing until
the time that the provider gave, or for a minute.

## Tests
`scripts/test.sh --plugins` runs `tests/` against invented answers, with `tests/plugins/app.lua` as a stand-in for the app. What is
common to the plugins is in the kit: `docs/contracts/plugin-v1.md`, section 5.

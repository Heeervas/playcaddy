# Achievements

`success-story.refresh` writes the achievements of a Steam game: Spanish names and texts, pictures, which ones he has, since when
and how rare they are. They go under the provider `successstory` with the keys that Steam gives, as the ones that came from Playnite,
so they are updated and not repeated. GOG, Epic and RetroAchievements need an account of his that the app cannot offer yet.

The app adds his key (of the Steam web, with his Steam number) to each request; the plugin only has a word that stands for it.

## Limits
Three requests. After an answer 429 it asks nothing until the time that the provider gave, or for a minute.

## Tests
`tests/` has a stand-in for the app with the shapes of `docs/contracts/plugin-v1.md` and invented answers:
`cat src/main.lua tests/test_success_story.lua | lua5.1 -`. The shared lines at the top of `src/main.lua` and of the tests are the same in
the other metadata plugins, since a plugin may not read another's files. Change them in all of them.

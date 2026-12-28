# GG.deals prices

`gg-deals.refresh` keeps what a Steam game costs now and the least it has cost, in official shops and in key shops, in euros.

The app adds his key (of GG.deals) to each request; the plugin only has a word that stands for it.

## Limits
One request. After an answer 429 it asks nothing until the time that the provider gave, or for a minute.

## Tests
`tests/` has a stand-in for the app with the shapes of `docs/contracts/plugin-v1.md` and invented answers:
`cat src/main.lua tests/test_gg_deals.lua | lua5.1 -`. The shared lines at the top of `src/main.lua` and of the tests are the same in
the other metadata plugins, since a plugin may not read another's files. Change them in all of them.

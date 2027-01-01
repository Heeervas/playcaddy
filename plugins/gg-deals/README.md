# GG.deals prices

`gg-deals.refresh` keeps what a game of his Steam library, or one with a link to its Steam page, costs now and the least it has cost, in official shops and in key shops, in euros.

The app adds his key (of GG.deals) to each request; the plugin only has a word that stands for it.

## Limits
One request. Between two jobs it leaves a second for each request. After an answer 429 it asks nothing until
the time that the provider gave, or for a minute.

## Tests
`scripts/test.sh --plugins` runs `tests/` against invented answers, with `tests/plugins/app.lua` as a stand-in for the app. What is
common to the plugins is in the kit: `docs/contracts/plugin-v1.md`, section 5.

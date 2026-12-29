# Extras of a game

`check-dlc.check` looks at how many extras (DLC) Steam or GOG sells for a game of theirs and how many are new since the last time.
An answer that is not a list of extras changes nothing. Which ones he owns is not known. It needs no key.

## Limits
One request. Between two jobs it leaves 1.5 seconds for each request. After an answer 429 it asks nothing until
the time that the provider gave, or for a minute.

## Tests
`scripts/test.sh --plugins` runs `tests/` against invented answers, with `tests/plugins/app.lua` as a stand-in for the app. What is
common to the plugins is in the kit: `docs/contracts/plugin-v1.md`, section 5.

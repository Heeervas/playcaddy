# Extras of a game

`check-dlc.check` looks at how many extras (DLC) Steam or GOG sells for a game of theirs and how many are new since the last time.
Which ones he owns is not known. It needs no key.

## Limits
One request. After an answer 429 it asks nothing until the time that the provider gave, or for a minute.

## Tests
`tests/` has a stand-in for the app with the shapes of `docs/contracts/plugin-v1.md` and invented answers:
`cat src/main.lua tests/test_check_dlc.lua | lua5.1 -`. The shared lines at the top of `src/main.lua` and of the tests are the same in
the other metadata plugins, since a plugin may not read another's files. Change them in all of them.

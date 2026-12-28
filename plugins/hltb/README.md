# HowLongToBeat

Shows on the game's page the times that the library already has. It asks for no new ones: on 28 December 2026
howlongtobeat.com answered a plain request, for a game and for a search alike, with a test for browsers in place of its data,
and this plugin does not get around it. The action `hltb.refresh` says so without asking anything, and no button offers it.

## Tests
`scripts/test.sh --plugins` runs `tests/` against invented answers, with `tests/plugins/app.lua` as a stand-in for the app. What is
common to the plugins is in the kit: `docs/contracts/plugin-v1.md`, section 5.

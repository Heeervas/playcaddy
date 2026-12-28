# HowLongToBeat

Shows on the game's page the times that the library already has. It asks for no new ones: on 28 December 2026
howlongtobeat.com answered a plain request, for a game and for a search alike, with a test for browsers in place of its data,
and this plugin does not get around it. The action `hltb.refresh` says so without asking anything, and no button offers it.

## Tests
`cat src/main.lua tests/test_hltb.lua | lua5.1 -`, with invented data. The shared lines at the top of `src/main.lua` and of the
tests are the same in the other metadata plugins, since a plugin may not read another's files. Change them in all of them.

# MindGame

How each game is for him: fun, relaxing, exciting, tense, sad, nostalgic, frustrating or boring, and more than one if he wants.
`mindgame.open`, in the menu of a game, puts a button for each at the end of its page until he says that he is done. The page
shows what he chose and the last day he changed it.

His notes and his score are in the app's own form for a game, so the plugin does not have others.

## Limits
No diary: the app has no field yet to type a text for one game in a plugin. The importer does not read what the MindGame
extension of Playnite kept.

## Tests
`scripts/test.sh --plugins` runs `tests/`, with `tests/plugins/app.lua` as a stand-in for the app. What is common to the plugins is in
the kit: `docs/contracts/plugin-v1.md`, section 5.

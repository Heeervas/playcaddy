# Media tools

Converts a game's cover (600x900), background (1920x1080) or icon (256x256) to the exact size of its place. It needs two things
that the app does not have yet, so its actions say so and no button offers them:

- `media.transform` with `game_id`, `media_id`, `width`, `height` and `fit = "cover"`, answered with `{"ok":true,"handle":"..."}`.
- `media.import` with that `handle` in place of an address.

## Tests
`cat src/main.lua tests/test_media_tools.lua | lua5.1 -`, with invented data. The shared lines at the top of `src/main.lua` and of
the tests are the same in the other metadata plugins, since a plugin may not read another's files. Change them in all of them.

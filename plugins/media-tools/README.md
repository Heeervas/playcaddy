# Media tools

Converts a game's cover (600x900), background (1920x1080) or icon (256x256) to the exact size of its place. It needs two things
that the app does not have yet, so its actions say so and no button offers them:

- `media.transform` with `game_id`, `media_id`, `width`, `height` and `fit = "cover"`, answered with `{"ok":true,"handle":"..."}`.
- `media.import` with that `handle` in place of an address.

## Tests
`scripts/test.sh --plugins` runs `tests/` against invented answers, with `tests/plugins/app.lua` as a stand-in for the app. What is
common to the plugins is in the kit: `docs/contracts/plugin-v1.md`, section 5.

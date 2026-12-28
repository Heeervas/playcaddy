# Metadata Utilities

Finds the genres, companies and series that his library has written in two ways, when only signs, spaces, accents, capitals or an emoji
tell them apart: "Eidos Montréal" and "Eidos-Montréal", "Adventure" and "🤠 Adventure". The settings have a button that looks through
the library, and then one for each pair and one for all of them. The name that more games have is the one that stays.

Nothing changes until he presses one of those buttons, and a list that he wrote by hand for a game stays as it is; the activity list says how
many did. Afterwards it looks again.

## Limits
Tags are left alone: some games have more of them than the app lets a plugin write in one go. He cannot choose the name that stays,
because a button carries no text.

## Tests
`scripts/test.sh --plugins` runs `tests/`, with `tests/plugins/app.lua` and `shelf.lua` as a stand-in for the app. What is common to
the plugins is in the kit: `docs/contracts/plugin-v1.md`, section 5.

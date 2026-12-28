# PCGamingWiki

`pcgamingwiki-metadata.refresh` reads what a game supports on a PC: HDR, ultra-wide screens, 120 FPS, controllers and saves in the
cloud. It adds them to the features that the game has and shows them as badges. It also fills an empty date, score, studio,
publisher, genres and series, and adds the link. It needs no key.

## Which game it is
The page in its only PCGamingWiki link. If the page names another Steam number than the game, nothing changes. Otherwise it searches the title: only the same title counts (without case, accents, spaces and signs), of the same
platform and at most a year apart when both sides say them. If more than one is left, it says so and changes nothing.
A link that leads to a game with another title changes nothing either.

## Limits
One request, two when it has to search. After an answer 429 it asks nothing until the time that the provider gave, or for a minute.

## Tests
`tests/` has a stand-in for the app with the shapes of `docs/contracts/plugin-v1.md` and invented answers:
`cat src/main.lua tests/test_pcgamingwiki_metadata.lua | lua5.1 -`. The shared lines at the top of `src/main.lua` and of the tests are the same in
the other metadata plugins, since a plugin may not read another's files. Change them in all of them.

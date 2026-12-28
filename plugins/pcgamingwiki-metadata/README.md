# PCGamingWiki

`pcgamingwiki-metadata.refresh` reads what a game supports on a PC: HDR, ultra-wide screens, 120 FPS, controllers and saves in the
cloud. It adds them to the features that the game has and shows them as badges. It also fills an empty date, score, studio,
publisher, genres and series, and adds the link. It needs no key.

## Which game it is
The page in its only PCGamingWiki link. If the page names another Steam number than the game, nothing changes.
Otherwise it searches the title: only the same title counts, of the same platform and at most a year apart when both sides say them.
Case, accents, spaces, signs and the name of an edition (such as "Gold Edition" or "GOTY") do not matter; a number, a remaster or a
remake is another game. If more than one is left, it says so and changes nothing. The record that it reads in the end has to be of
the same game too, also when a link led to it.

## Limits
One request, two when it has to search. Between two jobs it leaves two seconds for each request. After an answer 429 it asks nothing until
the time that the provider gave, or for a minute.

## Tests
`scripts/test.sh --plugins` runs `tests/` against invented answers, with `tests/plugins/app.lua` as a stand-in for the app. What is
common to the plugins is in the kit: `docs/contracts/plugin-v1.md`, section 5.

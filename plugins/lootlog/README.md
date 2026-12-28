# LootLog

How he got each game: bought, a gift, free, in a bundle or with a subscription. The menu of a game has the five
options, with a tick on the one he noted; pressing that one again forgets it. The page of the game says how he got it and when he noted
it, and the settings count the games of each way.

Before he says anything, a game whose source in Playnite was Xbox Game Pass or XCloud says that it came with a subscription. No
other source nor tag tells how a game was got, so nothing is said about the rest.

## Limits
No prices, and so no cost for each hour: the app has no field yet to type an amount for one game.

## Tests
`scripts/test.sh --plugins` runs `tests/`, with `tests/plugins/app.lua` as a stand-in for the app. What is common to the plugins is in
the kit: `docs/contracts/plugin-v1.md`, section 5.

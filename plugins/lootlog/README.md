# LootLog

How he got each game: bought, a gift, free, in a bundle or with a subscription. `lootlog.open`, in the menu of a game, puts the
five buttons at the end of its page; pressing one closes them. The page then says how he got it and when he noted it, and the
settings count the games of each way.

Before he says anything, a game whose source in Playnite was Xbox Game Pass or XCloud says that it came with a subscription. No
other source nor tag tells how a game was got, so nothing is said about the rest.

## Limits
No prices, and so no cost for each hour: the app has no field yet to type an amount for one game.

## Tests
`scripts/test.sh --plugins` runs `tests/`, with `tests/plugins/app.lua` as a stand-in for the app. What is common to the plugins is in
the kit: `docs/contracts/plugin-v1.md`, section 5.

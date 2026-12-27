# Twitch Links

Protocol v1 Lua package. **Add Twitch directory link** invokes `twitch-links.add`.
Example `action.invoke` parameters:

```json
{"action":"twitch-links.add","game_id":7,"title":"One & Two"}
```

The default is offline. Supply `title`, `game.name` or a game ID for a
`games.query` lookup. The generated URL is
`https://www.twitch.tv/directory/category/one-two`. The slug uses lowercase
ASCII letters and digits separated by single hyphens, at most 128 bytes.
Supply `slug` or an exact canonical `url` for titles whose official slug differs.
Alternate hosts, schemes, query strings, fragments and escapes are not accepted.
The settings slot describes both modes. `job.run` supports the same operation;
sync and metadata events are inert.

## Optional category check

`verify:true` requires a title and an existing `auth:twitch` session. A passive
`auth.request` must return `{authenticated:true,handle}`. The parent attaches
credentials for that handle to a single `GET https://api.twitch.tv/helix/games?name=...`;
no tokens are stored by the plugin. Only a 200 response with one exact game name
(case insensitive) qualifies. `category_verified` refers to the Helix category,
not a live check of the public directory page. If Helix supplies no slug, the
plugin derives one from its name. No silent downgrade on errors or mismatch.

`games.propose` receives `{game_id,mode:"merge",links:[{name:"Twitch",url}]}`.
The broker must merge without replacing unrelated links. `{ok:true}` acknowledges
the proposal; the plugin never opens a browser or writes game data directly.

## Tests

Evaluate `src/main.lua` followed by `tests/test_twitch_links.lua` as one Blood
`pkg/lua` chunk (500,000 steps, 16 MiB). The fixture returns the passed case
count, using synthetic broker responses rather than a live Twitch account.

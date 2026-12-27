# Link Utilities

Offline Protocol v1 Lua package. **Normalize & deduplicate links** invokes
`link-utilities.normalize`. Example `action.invoke` parameters:

```json
{"action":"link-utilities.normalize","game_id":7,"links":["https://GOG.com/game/example?utm_source=store"]}
```

Provide URL strings or objects with `url` / `Url` in `links` or `game.links`.
Imported `game.links_json` arrays also work. Otherwise the plugin queries the
exact ID via `games.query`. Limits per game:
64 links, 2,048 bytes per URL, 4,096 total URL bytes. The settings slot summarizes
the offline rules. `job.run` accepts the same inputs; sync and metadata events
never edit games automatically.

- Only HTTPS with DNS hostnames and no credentials, non-default ports, control
  characters or backslashes. Nothing is fetched or opened.
- Normalize scheme, host, default port, root slash and known `www` aliases.
  Label Steam, GOG, PCGamingWiki, HLTB, IGDB, Wikipedia, Twitch, YouTube,
  ProtonDB and SteamDB by host. Other valid sites use their hostname.
- Remove `utm_*`, `fbclid` and `gclid` case-insensitively while retaining path
  case, other query pairs in order and fragments. Deduplicate by normalized URL
  and sort by service name, then URL.
- `games.propose` receives `{game_id,mode:"replace",links:[{name,url},...]}`;
  `{ok:true}` acknowledges a proposal, not an applied change. Unsafe links are
  omitted. An all-invalid input never proposes an empty replacement.

## Tests

Evaluate `src/main.lua` followed by `tests/test_link_utilities.lua` as one Blood
`pkg/lua` chunk (500,000 steps, 16 MiB). The fixture supplies `host_call` and
returns the passed case count.

# Success Story

Protocol v1 Lua achievement summaries for one local game at a time. Import,
metadata changes, `job.run` and **Refresh achievements** share a refresh path.
`library.sync` is inert. All communication goes through `host_call`.

## Host inputs

```json
{"game_id":7,"provider":"steam","store_game_id":"220","job_id":8}
```

`action.invoke` adds `"action":"success-story.refresh"`. A nested `game` with
`id` works too. With only a local ID, `games.query` must return the matching
row in `games`. A game may have `sources` containing `plugin_id` and
`store_game_id`. Use `provider` to select a source; otherwise the first
supported source wins. Provider matching ignores case and a `-library` suffix.
An invalid explicit ID does not trigger a library lookup. One snapshot per
game, not a sum across stores.

| Provider | Required game identifier | Expected complete response |
| --- | --- | --- |
| `steam` | Steam AppID (`steam_appid` also accepted) | `playerstats.achievements` with `apiname`, `achieved`, `unlocktime`; missing percentages are joined by name from `achievementpercentages.achievements` |
| `gog` | Gameplay client ID (`client_id`) | `items` or `achievements` with `name` and `date_unlocked` |
| `epic` | Deployment ID (`deployment_id`) | `achievements` or `playerAchievements` with `achievementId`, `unlockTime` or `progress` |
| `retroachievements` | RA game ID (`ra_game_id`) | `Achievements` keyed by ID with `Title`, `DateEarned`, `NumAwarded`; `NumDistinctPlayersCasual` supplies the denominator |

`auth.request` is the **method**. Core requires a scoped `auth:<provider>`
capability per service. The noninteractive reply must provide a public account
identifier (`user_id`, `steamid`, `product_user_id` or `username`; use strings
for 64-bit IDs). The parent must bind credentials to the corresponding GET.
No API keys, access tokens or account identifiers are stored in the summary.
No login UI, `achievements.upsert` or direct store/database access.

## Cache and presentation

`kv.set` writes `success-story:<game_id>` with source identity, counts,
floored percentage, platinum (all unlocked, nonempty), unlocked tier counts
and up to three recent and three rarest unlocks. Rarity is a global percentage:
≤3 ultra-rare, ≤10 rare, otherwise common. Missing rates are unknown, not zero.
Highlights retain timestamps and available rates in basis points. Write keys
use a compact digest of the entire canonical summary. A successful empty set
clears old progress. Failures report through `jobs.progress` and the result;
429 is `rate_limited`, 5xx is `http_error`. No automatic retry.

`ui.resolve` never authenticates or fetches over HTTPS. Protocol v1 registers
`details.success-story` (the theme's SuccessStory section), not `game.section`;
the latter is accepted as an input alias. Resolve `component:"progress"` and
`component:"list"` separately. Empty data collapses the section, `game.badges`
and the `fullscreen.game` card. `game.context_actions` and
`settings.success-story` are static declarations.

## Offline verification and limits

From this directory: `cat src/main.lua tests/test_success_story.lua | lua5.1 -`.
For Blood `pkg/lua`, prepend `local only_case = N` to the concatenated chunk
and evaluate once per case with 500,000 steps, 16 MiB and depth 64. Each
selected case returns `"1"` on success. Fixtures are synthetic; authorization
checks do not establish live service availability or credential injection.

Supply compact complete responses (`status_code` and `body` as JSON text,
object, or Blood's compact byte vector). JSON is limited to 64 KiB and 16
levels; compact byte-vector envelopes to 32 KiB. A conservative density guard
rejects more than 768 commas per envelope (after byte expansion, including
commas in text) with `response_too_large`. VM limits also apply. Never truncate
an achievement set to fit; a partial set could produce a false 100% badge.

MIT; see [LICENSE](LICENSE).

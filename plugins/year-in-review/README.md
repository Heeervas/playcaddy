# Year in Review

**Generate Year in Review** runs locally. Example `action.invoke` (`job.run`
also accepts the year without `action`):

```json
{"action":"year-in-review.generate","year":2026}
```

Pass an integer year to `ui.resolve` to read `review:<year>` after a worker
restart. Within one worker the default is the last generated year, or `year`
provided at `initialize`. No system clock or network access.

The broker supplies compact, complete `games.query` and `sessions.query`
results, or pass `games` and `sessions` arrays inline:

- Games: `id`, `name`, optional `primary_source` (or `store`), `genres` strings,
  `completed_at` and `favorite_added_at`. Only dated events count; a current
  favorite flag or library import date does not establish when it happened.
- Sessions: `game_id`, `duration_s`, `started_at` with ISO year/month prefix,
  or monthly summaries with numeric `year` and `month` instead. Supply each
  duration once, never both raw sessions and overlapping summaries. Time is
  attributed to the start month, never added to imported lifetime playtime.

`settings.year-in-review` shows distinct played games, hours, top five (ties by
ID), most-played store, milestones, genre hours and twelve monthly totals.
Each distinct genre gets full credit for a game's hours, so categories overlap.
`fullscreen.home` highlights the leading title. Empty years collapse. Failed
queries and `has_more`/`truncated` pages leave previous reports untouched.

## Sandbox contract

Protocol v1 JSON strings only. `kv.get` returns `{"value":...}` (null when
missing); `kv.set` acknowledges with `{"ok":true}`. Writes carry a 16-hex
content fingerprint. Values over 6,000 encoded bytes are refused, not truncated.
Send compact inputs: 64 KiB and 16 nesting levels are parser ceilings, not a
promise that every input fits the host's 500,000-step / 16 MiB budget.

Offline tests: concatenate `src/main.lua` and `tests/test_year_in_review.lua`
with a newline, then evaluate the chunk in Blood `pkg/lua` or run from here:

```sh
cat src/main.lua tests/test_year_in_review.lua | lua5.1 -
```

MIT; see [LICENSE](LICENSE).

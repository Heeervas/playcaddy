# LootLog

Offline acquisition ledger. The **Record purchase / cost** context action accepts
these `action.invoke` parameters; the host supplies the fields, not a popup:

```json
{"action":"lootlog.record","game_id":7,"price_cents":420,"currency":"EUR","store":"GOG","purchase_date":"2026-03-01","tag":"bundle"}
```

One row per game. Recording again replaces that row. Use a three-letter uppercase
currency and integer hundredths (0–100,000,000), or `price_paid` in major units
with up to two decimals. Tags: `purchase` (default), `free` (zero only), `bundle`,
`subscription`. Enter only the amount allocated to this game, not a whole bundle
or recurring subscription fee. No currency conversion or recurring charges.

`details.lootlog` (also `details.details` in the reference theme) and `game.badges`
use the supplied `effective_playtime_s` or a fresh `games.query` lookup. The
hourly rate is rounded to the nearest cent. Unplayed games show the price or
**Free**. `settings.lootlog` totals each currency separately, dividing combined
spend by combined effective hours, not averaging individual rates. Missing
playtime suppresses the affected rate, never the spend. The broker supplies
`games` with `id` and `effective_playtime_s` for the requested `game_ids`.

The `ledger` KV value is an ordered array of `[game_id, cents, currency, store,
purchase_date, tag]`. One write updates it atomically; serialize edits per plugin.

## Sandbox contract

Protocol v1 JSON strings only. `kv.get` returns `{"value":...}` (null when
missing); `kv.set` acknowledges with `{"ok":true}`. Writes carry a 16-hex
content fingerprint. Values over 6,000 encoded bytes are refused, not truncated.
Send compact inputs: 64 KiB and 16 nesting levels are parser ceilings, not a
promise that every input fits the host's 500,000-step / 16 MiB budget.

Offline tests: concatenate `src/main.lua` and `tests/test_lootlog.lua`
with a newline, then evaluate the chunk in Blood `pkg/lua` or run from here:

```sh
cat src/main.lua tests/test_lootlog.lua | lua5.1 -
```

MIT; see [LICENSE](LICENSE).

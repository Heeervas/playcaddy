# Play Next

Select **Refresh Play Next picks** in the game context menu, or send this
`action.invoke` payload (`job.run` takes the same preferences without `action`):

```json
{"action":"play-next.refresh","top_n":10,"short_session":true}
```

The offline `games.query` result, or inline `games`, is an array of game rows
inside a `games` field. Include `id`, `name`, `effective_playtime_s` (missing =
zero), optional `genres`, `developers`, `tags` string arrays, `critic_score`
and `community_score` (0–100), and `hltb_main_s` or `hltb.main_story_s`.
No network calls or access to another plugin's KV.

Each facet contributes up to 20 points for its strongest match, proportional
to accumulated playtime relative to the most-played term. Each rating adds up
to 20. Unplayed adds 5; `short_session` (off by default) adds 15 for a known
main story of at most six hours. Scores are stored in tenths. Hidden, completed
and ≥2-hour games cannot appear. Ties favor smaller game IDs. A bounded ordered
array keeps only `top_n` picks (1–20, default 10) without sorting the library.

`fullscreen.home` and `settings.play-next` read only the `picks` cache. A
successful refresh with no candidates clears the shelf. Send compact complete
snapshots; a failed query or `has_more`/`truncated` page does not replace picks.

## Sandbox contract

Protocol v1 JSON strings only. `kv.get` returns `{"value":...}` (null when
missing); `kv.set` acknowledges with `{"ok":true}`. Writes carry a 16-hex
content fingerprint. Values over 6,000 encoded bytes are refused, not truncated.
Send compact inputs: 64 KiB and 16 nesting levels are parser ceilings, not a
promise that every input fits the host's 500,000-step / 16 MiB budget.

Offline tests: concatenate `src/main.lua` and `tests/test_play_next.lua`
with a newline, then evaluate the chunk in Blood `pkg/lua` or run from here:

```sh
cat src/main.lua tests/test_play_next.lua | lua5.1 -
```

MIT; see [LICENSE](LICENSE).

# Duplicate Hider

Offline PlayCaddy Protocol v1 Lua pilot. It proposes copy groups to Core; it
never changes games or hides, deletes or launches anything during a scan. Only
an explicit launch action can call `launch.request`. No network grant, private
hooks or dialogs.

## Scans

The host maps v1 methods to Lua globals and passes JSON strings. `library.sync`
and `job.run` accept a complete candidate set such as:

```json
{"games":[{"id":11,"name":"Quest II","primary_source":"steam","is_installed":false},{"id":9,"name":"Quest 2","primary_source":"gog","is_installed":true}]}
```

Without `games`, the plugin calls `games.query` for `{games:[...]}` including
hidden and secondary copies. A `game_id` scopes recomputation to that game's
group; the broker must include all candidate copies for `include_duplicates`.
`action.invoke` with `action: "duplicates.recompute"` always re-queries Core.
For large libraries, dispatch per game or in complete title-group batches. The
pilot rejects flagged partial pages (`has_more` or `truncated`); do not split a
group between requests. Each JSON input is limited to 64 KiB and 16 levels,
subject also to the host's per-call step budget.

Titles compare after ASCII case folding, trademark and punctuation cleanup,
whitespace normalization and Roman numeral conversion (I–XVI after the first
word, except X so Mega Man X stays distinct from Mega Man 10). Blank titles and
singletons produce no proposal. Editions and subtitles are retained.
Equal titles are a heuristic, not evidence that two releases are identical.
Core owns accepting or rejecting proposals.

Ranking, in order:

1. Installed before uninstalled.
2. Steam, GOG, Epic, EA, Ubisoft, Battle.net, Xbox, PlayStation, other. Set the
   plugin's `store_priority` KV value to an ordered array such as `["gog","epic"]`
   to move those stores first; omitted stores retain default relative order.
3. Higher `effective_playtime_s`, then `is_favorite`, then smaller numeric ID.

`duplicates.propose` sends `group_key`, `primary_game_id`, sorted
`member_game_ids` and a stable key covering all three. Retrying the same
proposal uses the same key. On rejection the plugin stops and reports how many
previous proposals succeeded. No direct library mutations or delete requests.

## Switching copies

`ui.resolve` takes `slot`, `game_id` and optionally `games` and a confirmed
`primary_game_id`. It returns `{slot,component,payload}` or JSON `null`.
`game.badges` shows stores, `details.game-relations` shows install/primary
status, and `game.context_actions` offers launch and promote for each copy.
The details suffix matches both the manifest slug rules and the theme's
`GameRelations` section.

The renderer keeps action IDs, so forward the selected ID, for example
`duplicates.switch_copy.launch.9`, as `action` along with the source `game_id`.
Alternatively pass the declared `duplicates.switch_copy` action with
`target_game_id` and `mode` (`promote` by default, or `launch`). Launch needs a
nonempty string `request_id` or `idempotency_key` unique to that click and
reused on retries. Both modes re-query membership before acting. Promotion
proposes a new primary; a later recompute reapplies ranking. The parent owns
routing action IDs, providing click identity and applying proposals.

## Offline tests

From this directory, run the entry and tests as one Lua 5.1 chunk:

```sh
cat src/main.lua tests/test_duplicate_hider.lua | lua5.1 -
```

MIT; see [LICENSE](LICENSE).

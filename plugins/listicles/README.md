# Listicles

Offline ranked lists and backlog queues. Use `game.context_actions` to dispatch
`action.invoke` with a case-sensitive list name (1–80 UTF-8 bytes) and game ID:

```json
{"action":"listicles.add","list":"Weekend Co-op","game_id":7}
{"action":"listicles.reorder","list":"Weekend Co-op","game_id":7,"rank":1}
{"action":"listicles.remove","list":"Weekend Co-op","game_id":7}
```

Adding creates a new list if necessary. Omit `rank` to append or choose a
one-based insertion position. For drag ordering, send the destination rank
**after** the move. Removing closes the gap and drops empty lists. Duplicate
adds and removals are harmless. A game can belong to multiple lists.

The `lists` KV record stores `{name,ids}` groups in creation order. Array
position alone determines rank; serialize edits to this document. No changes
to the library or Core collections. `settings.listicles` resolves all ranked
entries in one `games.query` batch (or inline `games` with `id` and `name`),
falling back to IDs for missing titles. `details.listicles` (reference alias
`details.game-relations`) and `game.badges` show only memberships for the
selected game.

## Sandbox contract

Protocol v1 JSON strings only. `kv.get` returns `{"value":...}` (null when
missing); `kv.set` acknowledges with `{"ok":true}`. Writes carry a 16-hex
content fingerprint. Values over 6,000 encoded bytes are refused, not truncated.
Send compact inputs: 64 KiB and 16 nesting levels are parser ceilings, not a
promise that every input fits the host's 500,000-step / 16 MiB budget.

Offline tests: concatenate `src/main.lua` and `tests/test_listicles.lua`
with a newline, then evaluate the chunk in Blood `pkg/lua` or run from here:

```sh
cat src/main.lua tests/test_listicles.lua | lua5.1 -
```

MIT; see [LICENSE](LICENSE).

# Duplicate Finder

Offline, diagnostic only. This never hides, promotes, groups or launches a game.
Use **Find similar copies** (`duplicate-finder.scan`) with a `game_id` to get
`similar` library IDs excluding that game. The settings report lists **all**
candidate clusters from the last successful scan, including the match reasons.
A clean scan replaces the report with an empty list.

`library.sync`, `job.run` and the action accept a complete candidate snapshot:

```json
{"games":[{"id":1,"name":"Quest II"},{"id":2,"name":"Quest 2 GOTY"}]}
```

Without `games` the plugin requests the snapshot from `games.query` including
hidden copies. A single pass indexes normalized titles; no all-pairs comparison.
`exact` ignores ASCII case, punctuation, trademark marks and whitespace.
`edition` ignores a trailing GOTY/Game of the Year, Definitive, Remastered
(with optional Edition), or Director's Cut. `numeral` folds I–XVI after the
first word, except X. Blank or >256-byte titles are skipped. These are hints,
not proof that releases are interchangeable.

The `report` KV value holds `scanned` and `clusters` (title, game_ids and reason
flags). `settings.duplicate-finder` reads it without rescanning. Repeated IDs
or flagged partial snapshots fail before replacement. Use compact, complete
candidate sets within the sandbox budget; never split a candidate cluster.

## Runtime and tests

Protocol v1 sandboxed Lua. Each JSON input is limited to 64 KiB and 16 levels;
project only needed fields to stay within the host's 500,000-step / 16 MiB
limits. Run offline from this directory as one Lua 5.1 chunk:

```sh
cat src/main.lua tests/test_duplicate_finder.lua | lua5.1 -
```

To test 80 duplicate pairs, evaluate `src/main.lua` plus
`tests/stress_pairs.lua` as a separate chunk in Blood's `pkg/lua` VM
with the limits above.

MIT; see [LICENSE](LICENSE).

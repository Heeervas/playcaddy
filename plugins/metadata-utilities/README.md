# Metadata Utilities

Offline taxonomy cleanup. `library.sync`, `metadata-utilities.preview` and
`job.run` (default) **only preview**. `settings.metadata-utilities` reads the
last `preview` KV summary: games scanned, games changed and fields changed.
To submit changes use `metadata-utilities.apply` or `job.run` with explicit
`dry_run:false`. A `game_id` restricts either operation to that game.

Supply `games` as a complete snapshot or omit it to use `games.query`.
Pass `rules` directly or configure the plugin's `rules` KV value with the same
object. Example preview:

```json
{"games":[{"id":1,"genres":["RPG","Role-Playing"],"developers":["Studio Ltd.","Studio"],"tags":["Steam Cloud"]}],"rules":{"developers":{"aliases":{"Studio Ltd.":"Studio"}},"tags":{"blocklist":["Steam Cloud"]}}}
```

Each configured field replaces its defaults. `genres` defaults to RPG →
Role-Playing; `tags` blocks Steam Cloud and Steam Trading Cards. `developers`,
`publishers` and `series` have no built-in mappings. Map multiple aliases to one
canonical spelling to merge. Matching ignores ASCII case and whitespace runs;
blocking checks both original and canonical terms. Conflicting destinations or
chains are invalid. Use `{}` for a field to disable its defaults. Values are
arrays of strings (≤256 bytes each); absent/null fields stay untouched.

After validation, only changed fields are proposed as replacements, e.g.
`games.propose` with `games:[{"id":1,"tags":[]}]` and a stable key covering
the entire batch. At most eight patches per call. Core owns acceptance. On
rejection `proposed` counts games in earlier successful batches, not committed
changes. Retry the same ordered input for identical keys. No direct DB writes.

## Runtime and tests

Protocol v1 sandboxed Lua. Each JSON input is limited to 64 KiB and 16 levels;
project only needed fields to stay within the host's 500,000-step / 16 MiB
limits. Run offline from this directory as one Lua 5.1 chunk:

```sh
cat src/main.lua tests/test_metadata_utilities.lua | lua5.1 -
```

For the 80-game apply regression, evaluate `src/main.lua` plus
`tests/stress_apply.lua` as a separate chunk in Blood's `pkg/lua` VM
with the limits above.

MIT; see [LICENSE](LICENSE).

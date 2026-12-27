# Flow Launcher Exporter

PlayCaddy Protocol v1 Lua plugin. It publishes `flow.json`, the read-only search
projection that the [Flow Launcher plugin](../../flow-launcher-plugin/README.md)
uses while PlayCaddy is closed. It is fully offline: no network, dialogs, direct
file access or database access.

## Projection

The file is what `playcaddy.ipc.decode_projection` accepts (`version` 1), plus an
informative `generated_at`, which that decoder ignores:

```json
{"version":1,"generated_at":"2026-12-27T16:00:00Z","games":[{"id":7,"legacy_guid":"…","name":"Portal",
"sorting_name":"","primary_source":"Steam","is_installed":true,"is_favorite":false,
"effective_playtime_s":5400,"last_activity":"","cover_path":"C:\\…\\cover.jpg",
"hltb_main_s":7200,"hltb_extra_s":null,"hltb_completionist_s":null}]}
```

Games come in ascending `id`; readers do their own ranking. Hidden games are left
out. Core refuses a whole file for one invalid row, so a row with a blank name or
a negative or fractional number is skipped and counted instead.

## How it works

The host allows 1 MiB per message and 500,000 VM instructions per call; a
3,400-game projection is about 1.6 MB. So:

- **Rebuild** (`flow.rebuild_index`, or the first event): reserves and persists
  a monotonic generation before staging; each job bounds raw query input before
  decoding and exports up to 20 games (and 32 KiB) into a content-addressed,
  immutable `flow.json.part-gG-pN-sS-HASH.json`, rejecting any single row above
  32 KiB or any projection above Core's 33,554,432-byte cap. The last clean job
  publishes all parts as `flow.json` in one atomic write. Up to 20 small games
  need one job and no parts.
- **One changed game**: reserves a new generation, writes a fresh
  generation-specific partition for its shard without overwriting committed
  partitions, and publishes `flow.json` again.
- **Changes during a rebuild** mark the active generation dirty so it is
  discarded without publishing stale rows and restarted under a fresh
  generation. After 25 events without a page of progress the export starts over,
  in case its job failed for good.
- **Failures** leave the last complete `flow.json` alone. Progress is in
  `kv` key `projection`, so running an interrupted job again continues it.

## Host contract

Core authorizes these calls today but does not execute them yet. This is what the
plugin expects of the broker, for the Contract v1 freeze:

| Call | Parameters | Expected |
|---|---|---|
| `games.query` | `after_id`, `limit`, `include_hidden:false`, `hide_secondary_duplicates:true` | `{"games":[GameSummary…],"has_more":bool}`: ids above `after_id`, ascending. Without `has_more`, one more query with `limit:1` finds out |
| `fs.write` | `scope:"flow"`, `path`, `atomic:true`, `idempotency_key`, `content` | Write the text to a sibling and rename it |
| `fs.write` | the same with `parts` instead of `content` | Concatenate `{"text":…}` and `{"path":…}` entries, then write atomically. **Refuse a request without `content` if `parts` is not supported** |
| `kv.get`, `kv.set` | `key`, `value` | `kv.get` returns `{"value":…}` |
| `jobs.enqueue` | `kind`, `payload`, `idempotency_key` | Later `job.run` with `{"job_id","kind","payload"}`; a repeated key does not queue twice |
| `jobs.progress` | `job_id`, `current`, `status` | Best effort |

- Scope `flow` is PlayCaddy's data directory, limited to `flow.json*`.
- Events arrive as `job.run` with `{"event":"game.played","game_id":7}`.
- The sandbox has no clock. Pass `generated_at` (UTC, RFC 3339) with an event or
  action; without it the field is an empty string.
- Run one call at a time, and run a job again if its worker dies.
- Core also writes `flow.json` itself (`AppRuntime.publish`). Both writers are
  atomic and use the same format; the host should pick one owner.
- The Lua host never calls `Vm.collect()`, so a worker runs out of its 16 MiB
  after about 50 pages. The export then resumes in a new worker. Collecting
  between calls avoids the restart.

## Tests

From this directory, concatenate the entry and test chunk so no loader is needed:

```sh
cat src/main.lua tests/test_flow_exporter.lua | lua5.1 -
```

MIT; see [LICENSE](LICENSE).

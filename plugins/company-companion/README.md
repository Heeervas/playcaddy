# Company Companion

Offline Protocol v1 Lua package. **Refresh company dossiers** invokes
`company-companion.refresh`; `library.sync` and `metadata.resolve` also refresh.
The `details.game-relations` list **More from this developer / publisher**
excludes the selected game, combines shared credits, and collapses without matches.
It neutralizes markup, script schemes and controls in game and company labels,
skips empty titles and ignores malformed cached dossiers.

## Data and broker expectations

- Pass a complete `games` array (up to 24 games) or omit it to use `games.query` with
  `include_companies`, hidden and secondary games included. Supply unique positive
  `id`, `name`, and `developers` / `publishers` (strings or `{name}` entries;
  singular `developer` / `publisher` strings also work). Names are whitespace
  normalized and ASCII case folded. Each game counts once per company **and role**.
- `kv.own` stores `developer:<name>` and `publisher:<name>` dossiers: `owned`,
  `installed` (`is_installed`), `total_hours` (`effective_playtime_s / 3600`),
  `average_rating` (only supplied 0–100 `user_score` or `rating`), `completed`
  (`completed:true` or status `Completed`), and up to five sample games per role.
  The sample bounds UI work, not the totals. Reads use `{value:...}`; writes
  require `{ok:true}`. Details accept `game` or look up `game_id`.
- Serialize refreshes. Query pages use `limit:6`, `offset`, stable ordering,
  `has_more` or `total`, and an immutable `revision` (or unique `request_id`
  with a stable snapshot). Return at most 24 credits per page. `jobs.enqueue`
  carries the next `payload` into `job.run`. A changed revision stops the scan.
  The `current` generation marker is written last. During a refresh, overwritten
  dossiers collapse until published; refresh again after a failed job.

## Tests

Run `tests/test_company_companion.lua` and `tests/test_company_boundaries.lua`
separately. Prepend `src/main.lua` to each fixture and evaluate it as one Blood
`pkg/lua` chunk (500,000 steps, 16 MiB). Each fixture supplies `host_call` and
returns the passed case count. No library or network access is needed.

# Game Relations

Offline. **Rebuild relations** (`game-relations.rebuild`), `job.run` and
`library.sync` take a complete projected snapshot, or request one via
`games.query` including hidden and secondary games. Example:

```json
{"top_n":3,"games":[{"id":1,"series":"Saga","tags":["space"]},{"id":2,"franchise":"Saga"}]}
```

Supply strings or arrays of strings. Each distinct shared series/franchise
scores 16, developer 8, publisher 4, genre 2 and tag 1 (`developers`,
`publishers`, `genres`, `tags`). Comparisons fold ASCII case and whitespace.
`top_n` defaults to 5 (1–10); lower IDs break ties. No self-links. Each
`related:<id>` KV record stores ranked `related_ids`, including `[]` for games
without matches. `details.game-relations` is v1's GameRelations section
(`game.section` is not a valid manifest slot). It collapses on empty results.
`settings.game-relations` explains ranking.

An inverted index avoids scanning unrelated games. Dense overlap can still
produce quadratic edges. After indexing, each call budgets 1,152 work units:
64 per target (including games without terms) plus the sizes of its posting
lists. The first target always runs. If `next_offset` is present, submit it
as `offset` with **the same ordered snapshot** and `top_n` until absent. This
pages target games only; every target sees the complete candidate set. On KV
failure, `saved` counts successful writes in this call and `next_offset` points
to the failed game. Truncated candidate sets are rejected, not stitched.

## Runtime and tests

Protocol v1 sandboxed Lua. Each JSON input is limited to 64 KiB and 16 levels;
project only needed fields to stay within the host's 500,000-step / 16 MiB
limits. Run offline from this directory as one Lua 5.1 chunk:

```sh
cat src/main.lua tests/test_game_relations.lua | lua5.1 -
```

For the Blood `pkg/lua` pagination regression, evaluate `src/main.lua` plus
`tests/stress_pages.lua` in a fresh VM per size (250 games with no tags;
120 or 150 with one shared tag). Start at offset 0. Use `Vm.call` to run
`test_page(size, offset)` once per page. Pass its return as the next offset
until it equals `size`. Keep the same VM and the limits above throughout.

MIT; see [LICENSE](LICENSE).

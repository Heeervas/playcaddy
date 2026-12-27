# PC Game Pass Catalog

PlayCaddy Protocol v1 Lua package. The catalog describes subscription availability, **not ownership or installation**. No sign-in, Playnite access or automatic import.

## Sync and propose

1. Run `library.sync` or `job.run` with `{"market":"US"}` (default US, two uppercase letters), or invoke `gamepass-catalog.refresh`. This reads Microsoft's PC, Leaving Soon and PC EA Play SIGLs from `https://catalog.gamepass.com/sigls/v2`. The PC list is authoritative. Both overlays must succeed before one `kv.set` replaces `catalog:<market>`. The result includes `count` and `product_ids`.
2. For `metadata.resolve`, `game.badges` or `details.details`, pass a 12-character uppercase Microsoft `product_id`, `game.product_id`, or a local `game_id` whose matching `games.query` row includes `product_id`. Only cached members appear; missing or removed entries collapse. `game.context_actions` and `settings.gamepass-catalog` are offline.
3. To opt in for a selected member, issue a separate `job.run` or `library.sync` with `{"market":"US","product_id":"9ABCDEF12345","propose":true}`. This keeps full catalog and product parsing in separate VM calls. Refresh the snapshot first. The context action never proposes games.

The parent must support exact `games.query` by product across sources (including hidden and secondary games), returning `games:[]` only on confirmed absence. An installed input, any match, partial query or query failure prevents a proposal. The title must match the requested product in `https://displaycatalog.mp.microsoft.com/v7.0/products` (`Browse`). Titles containing `javascript:`, `vbscript:` or `data:text/html` (case-insensitive) are rejected as `invalid_product` before proposal. `games.propose` sends `games:[…]`, `insert_only:true`, source/tag `gamepass-catalog` and `is_installed:false`. The parent must enforce insert-only atomically, including if a game was installed after the query. No existing game is patched.

## Broker and tests

`host_call` takes named JSON parameters and returns result JSON. HTTP expects `status_code` and `body`; send compact decoded JSON for large lists. Small JSON text and byte vectors also work. Requests ask for 15 s / 48 KiB; the independent 64 KiB JSON, 16-level and host instruction limits still apply. No redirects or automatic retries. HTTP 429 (`rate_limited`), 5xx (`server_error`) and malformed catalogs leave the prior snapshot intact. Provider list IDs can change.

Offline fixtures, no network: evaluate `src/main.lua` followed by `tests/test_gamepass_catalog.lua` in the same Lua 5.1 chunk. The chunk returns the number of cases passed. With a local interpreter:

```sh
cat src/main.lua tests/test_gamepass_catalog.lua | lua5.1 -
```

MIT; see [LICENSE](LICENSE).

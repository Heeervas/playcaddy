# GOG metadata

Standalone PlayCaddy Protocol v1 Lua provider. **Refresh GOG metadata**
(`gog-metadata.refresh`) and `settings.gog-metadata` are declarative.
Library sync is inert. All communication goes through `host_call`.

Pass `gog_id` to fetch the product from `api.gog.com/products/<id>` with
`expand=downloads,description,screenshots,videos,related_products`. Without
an ID, search `catalog.gog.com/v1/catalog` first. Only one distinct ID may
match the normalized title. If a direct lookup has neither genres nor features,
a catalog lookup can enrich it **only by the returned product ID**.

The proposal includes the title, plain description and lead, genres, features
and release date when supplied. Cover, icon, background and screenshots are
separate imports. Protocol-relative GOG paths become HTTPS; only
`images.gog-statics.com` and its `images-1` and `images-2` variants qualify.
Other GOG image shards are deliberately skipped. Download links are never used.

## Host contract

`metadata.resolve` and `job.run` take JSON such as `{"game_id":7,"title":"Portal 2"}`.
`action.invoke` adds `"action":"gog-metadata.refresh"`. A nested `game`
with `id` and `name` also works. The local ID is never a provider ID.
If neither title nor provider ID is supplied, `games.query` must return the
matching row in `games`. Normalization folds ASCII case, punctuation, spaces
and trademarks; it does not silently drop sequel numbers or edition names.

`games.propose` receives `game_id`, `provider`, `external_id` and `metadata`.
Up to six validated `media.import` requests follow
with `kind` and `url`. If an import fails, the result reports `proposed:true`
and how many imports were accepted; it does not mark the refresh cached.
`kv.set` records the successful mapping under `gog-metadata:<game_id>`;
`cached:false` distinguishes a cache failure from a failed proposal. Writes
are keyed by plugin, method and canonical JSON payload. Progress is best effort.

Use compact `status_code` + `body` responses (decoded JSON preferred; text
and small byte vectors also accepted). Each JSON input is limited to 64 KiB
and 16 levels; dense or heavily escaped bodies can hit the VM budget sooner.
HTTP 429 and 5xx return `rate_limited` and `server_error` without retry.
Tests use synthetic API replies, not a live-service guarantee.

## Offline tests

```sh
cat src/main.lua tests/test_gog_metadata.lua | lua5.1 -
```

In Blood `pkg/lua`, evaluate the concatenation with `sandbox_runner = true`
set first. Call `run_case(i)` for each index from 1 through the returned count,
with 500,000 steps per invocation, 16 MiB and depth 64. MIT; see [LICENSE](LICENSE).

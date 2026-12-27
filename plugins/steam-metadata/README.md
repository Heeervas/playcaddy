# Steam Store metadata

Standalone PlayCaddy Protocol v1 Lua provider. **Refresh Steam Store metadata**
(`steam-metadata.refresh`) and `settings.steam-metadata` are declarative.
Library sync is inert. All communication goes through `host_call`.

Pass `steam_appid` to get Steam Store `appdetails`. Otherwise `storesearch`
must return a single distinct application ID with a matching normalized title.
Both calls use `store.steampowered.com`; only a successful app record with
the requested `steam_appid` is eligible. The field filter limits unrelated data.

The proposal includes descriptions, developers, publishers, genres, categories,
release date, Metacritic (`critic_score`), controller and Steam Deck features
when reported. Deck status is not inferred from controller support. Capsule,
header, background and screenshots require exact HTTPS hosts from the four
Steam CDN entries in `plugin.toml`; even the API host is not an image CDN.

## Host contract

`metadata.resolve` and `job.run` take JSON such as `{"game_id":7,"title":"Portal 2"}`.
`action.invoke` adds `"action":"steam-metadata.refresh"`. A nested `game`
with `id` and `name` also works. The local ID is never a provider ID.
If neither title nor provider ID is supplied, `games.query` must return the
matching row in `games`. Normalization folds ASCII case, punctuation, spaces
and trademarks; it does not silently drop sequel numbers or edition names.

`games.propose` receives `game_id`, `provider`, `external_id` and `metadata`.
Up to six validated `media.import` requests follow
with `kind` and `url`. If an import fails, the result reports `proposed:true`
and how many imports were accepted; it does not mark the refresh cached.
`kv.set` records the successful mapping under `steam-metadata:<game_id>`;
`cached:false` distinguishes a cache failure from a failed proposal. Writes
are keyed by plugin, method and canonical JSON payload. Progress is best effort.

Use compact `status_code` + `body` responses (decoded JSON preferred; text
and small byte vectors also accepted). Each JSON input is limited to 64 KiB
and 16 levels; dense or heavily escaped bodies can hit the VM budget sooner.
HTTP 429 and 5xx return `rate_limited` and `server_error` without retry.
Tests use synthetic API replies, not a live-service guarantee.

## Offline tests

```sh
cat src/main.lua tests/test_steam_metadata.lua | lua5.1 -
```

In Blood `pkg/lua`, evaluate the concatenation with `sandbox_runner = true`
set first. Call `run_case(i)` for each index from 1 through the returned count,
with 500,000 steps per invocation, 16 MiB and depth 64. MIT; see [LICENSE](LICENSE).

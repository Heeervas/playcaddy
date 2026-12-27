# PCGamingWiki metadata

Standalone PlayCaddy Protocol v1 Lua provider. **Refresh PCGamingWiki metadata**
(`pcgamingwiki-metadata.refresh`) and `settings.pcgamingwiki-metadata` are declarative.
Library sync is inert. All communication goes through `host_call`.

Pass `steam_appid` for a Cargo `Infobox_game` lookup, or supply a title for
MediaWiki search. Title text never enters a Cargo expression. A single page
must match; `action=parse&prop=wikitext` reads its technical template fields.
Both requests use `https://www.pcgamingwiki.com/w/api.php`.

The proposal carries a percent-encoded wiki link, tags, features, engine and
DRM where present. Only recognized positive values enable HDR, ultrawide,
120+ FPS, controller or cloud support. DirectX and Vulkan can also be
identified from API version fields. This is a line-oriented reader for named
template parameters, not a general wikitext renderer. Missing or unknown
values do not assert support. `game.badges` reads only this game's last
cached features. Without eligible labels it returns `null`. No media access.

## Host contract

`metadata.resolve` and `job.run` take JSON such as `{"game_id":7,"title":"Portal 2"}`.
`action.invoke` adds `"action":"pcgamingwiki-metadata.refresh"`. A nested `game`
with `id` and `name` also works. The local ID is never a provider ID.
If neither title nor provider ID is supplied, `games.query` must return the
matching row in `games`. Normalization folds ASCII case, punctuation, spaces
and trademarks; it does not silently drop sequel numbers or edition names.

`games.propose` receives `game_id`, `provider`, `external_id` and `metadata`.
`kv.set` records the successful mapping under `pcgamingwiki-metadata:<game_id>`;
`cached:false` distinguishes a cache failure from a failed proposal. Writes
are keyed by plugin, method and canonical JSON payload. Progress is best effort.

Use compact `status_code` + `body` responses (decoded JSON preferred; text
and small byte vectors also accepted). Each JSON input is limited to 64 KiB
and 16 levels; dense or heavily escaped bodies can hit the VM budget sooner.
HTTP 429 and 5xx return `rate_limited` and `server_error` without retry.
Tests use synthetic API replies, not a live-service guarantee.

## Offline tests

```sh
cat src/main.lua tests/test_pcgamingwiki_metadata.lua | lua5.1 -
```

In Blood `pkg/lua`, evaluate the concatenation with `sandbox_runner = true`
set first. Call `run_case(i)` for each index from 1 through the returned count,
with 500,000 steps per invocation, 16 MiB and depth 64. MIT; see [LICENSE](LICENSE).

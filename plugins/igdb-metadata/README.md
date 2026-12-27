# IGDB metadata

Standalone PlayCaddy Protocol v1 Lua provider. **Refresh IGDB metadata**
(`igdb-metadata.refresh`) and `settings.igdb-metadata` are declarative.
Library sync is inert. All communication goes through `host_call`.

Pass `igdb_id` for a numeric `where` query, or supply a title for a bounded
APICalypse search. Quotes and backslashes are escaped and controls replaced
with spaces. Only one distinct ID may match the normalized title.

`auth.request` is the RPC. Protocol v1 requires **`auth:twitch`**, not
`auth.request`, as the manifest capability. The optional `twitch.settings`
KV object selects `grant_type` (`client_credentials` by default, or
`user_token`) and a public `client_id`. The Twitch broker must resolve the
noninteractive request and supply `access_token` (or `token`) and, if not
configured, `client_id`. It owns any secret, renewal and login. Bearer data
is used only in the HTTPS headers sent to `api.igdb.com/v4/games`, never in
KV, progress, URLs, idempotency keys or UI. Missing authorization returns
`auth_required` without launching a login.

The proposal includes summary, storyline, fractional ratings, first release
(Unix seconds), platforms, genres, themes, developers and publishers when
available. Cover (`t_cover_big`), artwork and screenshot (`t_1080p`) URLs
are built from restricted image IDs on `images.igdb.com` only.

**Integration dependency:** the current Core authorizer checks the provider
and URL but its documented HTTPS envelope is GET-only. The parent adapter
must implement the Twitch grant and forward POST, headers and body. Passing
the permission and fixture tests is not proof of an authenticated live call.

## Host contract

`metadata.resolve` and `job.run` take JSON such as `{"game_id":7,"title":"Portal 2"}`.
`action.invoke` adds `"action":"igdb-metadata.refresh"`. A nested `game`
with `id` and `name` also works. The local ID is never a provider ID.
If neither title nor provider ID is supplied, `games.query` must return the
matching row in `games`. Normalization folds ASCII case, punctuation, spaces
and trademarks; it does not silently drop sequel numbers or edition names.

`games.propose` receives `game_id`, `provider`, `external_id` and `metadata`.
Up to six validated `media.import` requests follow
with `kind` and `url`. If an import fails, the result reports `proposed:true`
and how many imports were accepted; it does not mark the refresh cached.
`kv.set` records the successful mapping under `igdb-metadata:<game_id>`;
`cached:false` distinguishes a cache failure from a failed proposal. Writes
are keyed by plugin, method and canonical JSON payload. Progress is best effort.

Use compact `status_code` + `body` responses (decoded JSON preferred; text
and small byte vectors also accepted). Each JSON input is limited to 64 KiB
and 16 levels; dense or heavily escaped bodies can hit the VM budget sooner.
HTTP 429 and 5xx return `rate_limited` and `server_error` without retry.
Tests use synthetic API replies, not a live-service guarantee.

## Offline tests

```sh
cat src/main.lua tests/test_igdb_metadata.lua | lua5.1 -
```

In Blood `pkg/lua`, evaluate the concatenation with `sandbox_runner = true`
set first. Call `run_case(i)` for each index from 1 through the returned count,
with 500,000 steps per invocation, 16 MiB and depth 64. MIT; see [LICENSE](LICENSE).

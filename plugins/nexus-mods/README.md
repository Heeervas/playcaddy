# Nexus Mods

PlayCaddy Protocol v1 Lua package. Shows recent Nexus activity for a game, without inspecting installed files, downloading mods or changing endorsements.

## Check a game

Pass `{"game_id":7,"nexus_domain":"skyrim"}` to `metadata.resolve` or `job.run`. `action.invoke` adds `"action":"nexus-mods.check"`. A nested `game` with `id` and `nexus_domain` also works. A missing domain uses the prior mapping under `mods:<game_id>` or the matching `games.query` row. No fuzzy title guesses.

Four GETs below `https://api.nexusmods.com/v1/` validate the game (`games/<domain>.json`), read `user/tracked_mods.json`, `games/<domain>/mods/latest_updated.json` and `user/endorsements.json`. **Updates** counts distinct tracked IDs in the latest feed for this game, not locally outdated versions. The first matching update supplies a link. Endorsements count distinct mods marked `Endorsed` by this account in this domain.

Only a complete check replaces the domain, totals and latest tracked ID in plugin-owned KV. Clear this cache when changing accounts. `game.badges` and `details.nexus-mods` read it without network or auth; absent or invalid summaries collapse. Links are constructed only under `https://www.nexusmods.com/`, not fetched. Settings and **Check Nexus Mods updates** are declarative.

## Broker requirements

`auth.request` with provider `nexus-mods`, `kind:"api_key"` and `interactive:false` must return an opaque `handle`. The parent must bind `http.request.auth_handle` to that provider and exact API host, inject the `apikey` header and supply the required application identification. Never give Lua the API key. The v1 manifest broker authorizes calls; that alone does not implement credential injection.

Return `status_code`, compact JSON `body` and a `headers` object. The plugin reports daily/hourly `X-RL-…-Remaining` and reset values when supplied. Zero remaining stops subsequent calls in the check. HTTP 429 (`rate_limited`) includes available quota and numeric `Retry-After` seconds; 5xx returns `server_error`. No retries, redirects or quota estimates. The parent schedules future checks and must forward headers for proactive throttling across jobs.

GETs request 15 s / 48 KiB. Each JSON input is limited to 64 KiB and 16 levels; use compact decoded bodies within the host's step budget. Text and small byte vectors are accepted. Offline fixtures do not prove live authenticated access. Evaluate both files in one chunk (returns the pass count):

```sh
cat src/main.lua tests/test_nexus_mods.lua | lua5.1 -
```

MIT; see [LICENSE](LICENSE).

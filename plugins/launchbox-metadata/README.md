# LaunchBox Metadata

PlayCaddy Protocol v1 Lua provider. Use **Refresh LaunchBox metadata** from the
game menu, or pass this object to `metadata.resolve` or `job.run`:

```json
{"game_id":7,"title":"Example","platform":"Windows","source":"local"}
```

`action.invoke` adds `"action":"launchbox-metadata.refresh"`. A nested `game`
with `id`, `name` and optionally `platform` works too. Without a title, the
provider queries only the matching local game. It requires a unique exact
ASCII case-insensitive title and, when supplied, platform. Ambiguous matches
and local failures never trigger a network fallback.

## Sources

- **Local (default):** `fs.read` requests `Metadata.xml` under the `launchbox`
  grant, with `title`, `platform` and `max_bytes:49152`. Return `{content}` or
  `{body}` as XML text. A full distribution dump is too large for the VM:
  supply a small extracted file or have the broker return a complete slice
  with matching `Game` and `GameImage` records. Mark incomplete reads
  `truncated:true`. The reader handles flat fields and XML entities, not
  archives, DTDs or CDATA. No arbitrary path is accepted.
- **Online (`source:"online"`):** GET the public [GamesDB search](https://gamesdb.launchbox-app.com/games/search)
  by title. A compact HTML results page can supply an exact card's front
  cover. Search snippets are truncated, so the plugin does **not** substitute
  them for full descriptions. Use XML for complete metadata. Large pages or
  changed markup can prevent a match.

The local reader maps Overview to description, release year/date to year,
developer, publisher, semicolon-separated genres, ESRB/age rating, cooperative
and max players. `GameImage.DatabaseID` must match the game; Box - Front,
Fanart - Background and Clear Logo become cover, background and logo proposals.
Only HTTPS on `images.launchbox-app.com` is eligible. Importing local metadata
can therefore propose remote media; the host controls actual downloads.

## Protocol and offline verification

`library.sync` is an explicit skipped success. `ui.resolve` supports only
`game.context_actions` and `settings.launchbox-metadata`. HTTP replies need
`status_code` (or `status`) and `body` (compact HTML text or byte vector).
Non-200 responses, including 429 and 5xx, return `ok:false` with the status.
Use small responses: the local JSON reader caps inputs at 64 KiB and depth 16;
the host's 500,000-step / 16 MiB limits can bind earlier, especially for byte
vectors. The host owns transport, deadlines, credentials and redaction.

`games.propose` sends `game_id`, `provider`, `external_id` and nonempty
`fields`; `media.import` sends the same identity plus `kind` and `url` (up to
12 distinct pairs). Writes require `ok:true`. Keys include the operation, canonical
payload length and two 32-bit hashes, not the payload itself. Identical retries
reuse the key; a later failure does not roll back earlier acknowledged proposals.

For each `tests/test_*.lua`, concatenate `src/main.lua` and that file in a
separate Blood `pkg/lua` evaluation (500,000 steps, 16 MiB). The HTTP and
write tests exercise 8 KiB inputs. Tests use synthetic broker replies,
not live provider sessions. Core authorization checks permissions, not the
availability of the host adapters described above. [MIT](LICENSE).

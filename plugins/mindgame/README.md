# MindGame

A private, offline notebook for each game. **Add personal note** in
`game.context_actions` and `settings.mindgame` routes to the same declarative
`action.invoke` update. The host supplies the selected game and fields:

```json
{"action":"mindgame.save","game_id":7,"note":"Return to the garden","moods":["Cozy","Curious"],"score":9,"entry":{"id":"visit-3","date":"2026-03-01","text":"Found a new path"}}
```

Send only the fields to change. Missing and null fields leave previous data
alone. `note` (2,048 UTF-8 bytes) replaces the note; `""` clears it. `moods`
replaces up to eight tags of 32 bytes each; `[]` clears them. `score` is an
integer from 1 through 10. Supply a stable, distinct `entry.id` (64 bytes) per
journal entry, `text` (1,024 bytes) and an optional `date` label (32 bytes).
Replaying an identical entry does not append or reapply edits; reusing an ID
with different contents fails. Serialize edits to the same `notes:<game_id>`.

`details.notes` shows the note, review, mood tags and newest journal entries
first. Empty sections collapse. Display filtering preserves line breaks in notes
and journal text without changing the saved contents.
Notes are plain text and stay in plugin-owned local storage, not game metadata.

## Sandbox contract

Protocol v1 JSON strings only. `kv.get` returns `{"value":...}` (null when
missing); `kv.set` acknowledges with `{"ok":true}`. Writes carry a 16-hex
content fingerprint. Values over 6,000 encoded bytes are refused, not truncated.
Send compact inputs: 64 KiB and 16 nesting levels are parser ceilings, not a
promise that every input fits the host's 500,000-step / 16 MiB budget.

Offline tests: concatenate `src/main.lua` and `tests/test_mindgame.lua`
with a newline, then evaluate the chunk in Blood `pkg/lua` or run from here:

```sh
cat src/main.lua tests/test_mindgame.lua | lua5.1 -
```

MIT; see [LICENSE](LICENSE).

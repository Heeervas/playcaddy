# Media Tools

Artwork conversion, splash frames and background rotation, replacing Playnite's
ImageMagick, SplashScreen and BackgroundChanger workflows. No network or filesystem
access, and no external programs: Core does the image work through `media.transform`.

## Presets

| Action | Source role | Result |
|---|---|---|
| `media-tools.optimize_cover` | `cover` | 600×900 `cover` |
| `media-tools.optimize_hero` | `background`, `hero` | 1920×620 `hero` |
| `media-tools.optimize_icon` | `icon` | 256×256 PNG `icon` |
| `media-tools.optimize_splash` | `background`, `hero` | 1920×1080 `splash`, with the logo if there is one |

A click checks the source and queues a background job. The job reads the media again,
calls `media.transform`, then `media.import` with `replace_policy: "atomic_new_file"`. The
result is imported only if Core reports exactly the requested size and returns a positive
write acknowledgement (`ok: true` or 2xx `status_code`; `null`, non-2xx or error replies
are rejected). Hero and splash are separate roles, so the original background is kept.

Sources are refused when fitting would crop away more than half of the picture, when
they would be enlarged more than twice, or when the format is not PNG, JPEG, WebP or
BMP. Unknown dimensions are allowed, because the result is checked anyway.

`media-tools.configure` sets `format` (`webp` by default, or `png`) and WebP `quality`
(1 to 100, default 85).

## Background rotation

`media-tools.set_rotation` stores a playlist per game:

```json
{"action":"media-tools.set_rotation","game_id":7,"media_ids":[2,5,6],"order":"shuffle","trigger":"played"}
```

- 2 to 50 distinct artwork images that belong to the game, have an eligible artwork role
  (`background`, `cover`, `hero`, `screenshot`, `logo`, `icon`) or a positively verified
  image MIME (`image/png`, `image/jpeg`, `image/webp`) — never trailers, audio, or unknown
  MIME types — and suit a 1920×1080 background
- `order`: `sequential` or `shuffle` (a fixed mixed order that shows every image once per cycle)
- `trigger`: `played` advances on `game.played`; `manual` only with **Next background**
- `"clear": true` removes the playlist

The host must send `"event":"game.played"` with `metadata.resolve`. Rotation jobs
re-verify each entry's ownership and artwork eligibility via `games.query` before calling
`media.import`; deleted, reclassified, or refused entries are skipped.

## Host contract

`games.query` with `include_media: true` must return each game's `media` rows with `id` and
`role`, plus `width`, `height` and `mime` when known. `media.transform` must return
`{handle, width, height}`.

## Tests

From this directory:

```sh
cat src/main.lua tests/test_media_tools.lua | lua5.1 -
```

In the sandbox, load both files as one chunk and call `run_test(1)`, `run_test(2)`
and so on, so each test gets its own step budget. MIT; see [LICENSE](LICENSE).

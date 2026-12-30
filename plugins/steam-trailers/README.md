# Steam Trailers

**Ajustes → Plugins → Steam Trailers** offers 720p (default), 1080p and **Solo vídeo corto**. Choose the quality and whether to use YouTube with the tick buttons. Save paths with **Guardar ruta**; **Guardar ajustes** saves a snapshot of the options in the plugin's own `config` KV entry. The host's file fields always take precedence, including when cleared. No tool is installed by PlayCaddy.

- **Traer vídeos y tráiler** on a game brings the Steam preview first (roughly 2 MB, six seconds, silent). Full trailers have their own `trailer` role. A failed optional download does not discard the preview.
- **Traer los que faltan** scans in pages, then rechecks each game before filling missing roles. It can add full trailers to a library that already has previews, or previews to games with full trailers. Full downloads run one game per queued job. Run it again to pick up gaps.
- The general metadata refresh has its own role selection. This version of Core grants Steam Trailers only `microtrailer` there. Use the plugin's own actions for full trailers.

## Sources and tools

1. Steam store movie records, highlighted first. The plugin tries direct MP4 (`max`, then `480`) without external programs. These are provider renditions, not rescaled. Normal `media.import` limits apply (64 MiB per video).
2. For Steam HLS, install **ffmpeg.exe**. The host selects the highest available H.264 variant at or below the chosen height and requires an audio track. It copies streams without re-encoding, up to 180 seconds.
3. GOG product videos and RAWG movie links can supply direct MP4s. These need a GOG source/product link or RAWG game link. RAWG additionally needs its own optional key on this card; the host seals and adds it to API requests, never borrowing a different plugin's key.
4. With YouTube enabled, **yt-dlp.exe** and **ffmpeg.exe** can fetch a linked video if no full trailer was obtained. IGDB Metadata adds the first valid `videos[1].video_id` as a YouTube link on metadata refresh. Steam Trailers also accepts `youtube.com/watch?v=…` and `youtu.be/…` links. If no source or linked video succeeds and the **yt-dlp** path is set, the plugin searches for the game name plus **Sufijo de búsqueda en YouTube (tráilers)** (default: `gameplay showcase no commentary`). The field overrides the `youtube_query_suffix` configure option. Search considers only the first result, up to 10 minutes; it cannot verify the match or channel ownership. Only download videos you are entitled to keep.

Use trusted local executables and absolute paths. Blank fields look for each program under `C:\Program Files\<tool>` and `C:\<tool>`, including `bin` subdirectories. The library service has no process PATH. If either program is elsewhere, save its full path here. Missing tools leave direct downloads available. Tool output is limited to 120 MiB (720p) or 220 MiB (1080p); typical sizes vary with duration and bitrate.

The v1 broker carries `operation: "media.import_trailer"` on `media.import` with `game_id`, `role: "trailer"`, `quality`, `idempotency_key` and exactly one of `hls_url`, `youtube_id` or `youtube_search` (plain terms, 160 UTF-8 bytes maximum). The host requires the corresponding `run:` and network permissions, resolves executable paths itself and builds fixed argument vectors. It uses `Programs.run_contained` on the library service, not the renderer; the service waits for each invocation (at most 90 seconds). Temporary files are discarded on exit. Verified MP4s go through the ordinary transactional, content-named media writer.

## Tests

`scripts/test.sh --plugins` exercises the plugin in the app's Lua with fixtures. `scripts/test.sh -k trailer_fetch` exercises the manifest, playlist parser, guards and contained-program probes. Neither contacts a live service or needs real executables.

# Play State

**Full Access / Trusted — disabled until explicitly approved in Settings →
Plugins & Permissions.** Suspending a game requires an unsandboxed Windows
process handle. Only the launcher may start this worker, on private stdio pipes,
headless in a Job Object. The job bounds resources and cleanup; it is not a
sandbox. No keyboard hooks, windows, foreground calls, network or credentials.

## Build and test

From this package on Windows x64, with Python 3.12 and PyInstaller 6 installed:

```bat
py -3.12 -m PyInstaller --onedir --console --name play-state --specpath build src/worker.py
```

Keep the entire `dist/play-state/` folder. Start `play-state.exe` directly
from `playcaddy.exe` with `CREATE_NO_WINDOW` and redirected handles. Do not use
`--windowed` (disables stdio) or a self-extracting launcher (changes parent PID).
Build outputs are not source. Linux offline tests, Python 3.11+:

```sh
python3 -B -m unittest discover -s tests -v
```

## Protocol v1

UTF-8 NDJSON, 1 MiB per line, one outstanding request per direction. Start with
`initialize` and `{"protocol":1}`. Consent is a launcher gate, **not** a field
accepted from the wire. Optional `deadline_ms` is absolute Unix time. Reply to
nested `plugin:N` requests before sending another request. A `cancel` notification
with `id` in params can interrupt a broker exchange; still return the broker reply.

- `job.run` starts a session with e.g. `{"event":"game.started","game_id":7,
  "session_id":42,"pid":5678,"pause_on_blur":true}`. One active launch only.
  Always pass the same three positive integer IDs for jobs. A click brings only
  `action_id` and `game_id`, and acts on the session this worker already watches;
  for any other game it answers why it cannot, in Spanish.
- `sessions.query` with `game_id` and `active_only:true` must return the
  **launcher-owned** `active` row: the three IDs, `origin:"playcaddy"`,
  `launcher_pid`, full `image_path` and `created_100ns` (the decimal string
  of the creation FILETIME from GetProcessTimes). Never reflect caller input.
  Missing registration fails closed. The adapter verifies the launcher, game
  image, creation time, user SID and noncritical process, excludes Windows,
  PlayCaddy, self, parent and reserved PIDs, and holds one handle throughout.
  Each new suspension rechecks registration. Resume needs no new permission
  to undo our own suspension. Native NT suspend/resume can fail, e.g. on
  protected games; no elevation, alternate target or retry by PID.
- The interactive host forwards focus and AFK **edges** via `job.run` events
  `game.focus_changed` (`focused` boolean) and `game.afk_changed` (`afk`
  boolean). Forward the user's global shortcut as `action.invoke` with
  `action_id:"play-state.hotkey"` and an increasing positive `sequence` per
  session (without one, every press counts). The hidden desktop cannot observe interactive desktop input.
  Background shortcuts cannot start a manual pause. Explicit `play-state.pause`
  and `play-state.resume` set/clear manual suspension. Focus auto-pause is
  opt-in; AFK excludes time without itself suspending the game.
- `game.stopped` via `job.run` returns the final `active_s` and `paused_s`.
  Monotonic nanoseconds accumulate separately, counting overlapping reasons
  once; only whole seconds are reported. Include a positive `job_id` for
  passive `jobs.progress`. Rejection, deadline expiry or cancellation of that
  progress call sets `progress_delivered:false` without losing final totals.
  `metadata.resolve` by `game_id` returns a snapshot
  or null. `library.sync` is empty. `ui.resolve` returns declarative badges,
  context actions or settings rows for the manifest slots.
- `cancel` with `session_id`, `shutdown` and EOF release a manual or automatic
  suspension before closing. Session cancellation during a registration recheck
  aborts the pending pause; still send the matching broker reply. A failed
  resume is not reported as success.

**Not possible yet:** the app starts a worker for one job and ends it, sends none of the
events and does not answer `active_only`, so there is never a session: no badge and no
button appear, and a press answers "PlayCaddy no puede pausar este juego ahora". Core must deliver the events, retain the worker
through the session and use `active_s` with `finish_session_with_duration`,
not elapsed wall time. This branch's public broker authorizes `sessions.query`
but does not supply that live launcher row or wire the duration into the ledger.
No database access or private bypass. A forced kill cannot run cleanup; the
launcher must arrange recovery for suspended games before enabling hard kills.
Windows execution and the end-to-end ledger still require host verification.

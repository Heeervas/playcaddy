# WebView2 sign-in shim

Runs one store sign-in in a temporary WebView2 window and returns the callback URL. Use it only for
stores that cannot sign in through the system browser and `playcaddy://auth/<provider>`. The API is
in `win_webview2.h`, and `playcaddy.winshim` (`core/winshim/webview.blood`) is its Blood side.

## Build

Add this to `shims/windows/build_smoke.ps1` and to the app's `ffi` block:

- Source: `webview2\win_webview2.c`. It needs `platform\win_platform.c` for the shared helpers.
- Libraries: none beyond the ones already listed (`kernel32`, `user32`, `ole32`).
- WebView2 SDK: not needed to build. The COM methods in use are declared in the source file.

Ship `WebView2Loader.dll` (x64) next to `playcaddy.exe`. It is loaded only while a sign-in or an
availability check runs, from the application directory or System32. Without it, or without the
WebView2 Runtime, the result is `PC_ERR_NOT_FOUND` and the caller should open the system browser.

## Containment

WebView2 creates its browser process itself, as a child of PlayCaddy, so the shim cannot create it
inside a Job Object. It does this instead:

1. Each run gets a new folder, `%TEMP%\PlayCaddyWebView2-<pid>-<seq>`. WebView2 shares a browser
   between users of the same folder, so a new folder means a browser of its own.
2. While the browser starts, the shim moves every new `msedgewebview2.exe` child and its
   descendants into a job with `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`. Chromium's sandboxed children
   can need a job of their own, with the same limit.
3. Only when `get_BrowserProcessId` confirms that the browser is in a job does the first page load.
   Every later process starts inside the job.
4. Teardown closes the controller, waits briefly, terminates the jobs, looks for new processes
   again, and only then counts what is left. `residual_processes` is that count. If it is not 0,
   the run fails and returns no callback.
5. The profile folder is deleted, without following junctions or symbolic links.

If PlayCaddy crashes, Windows closes the job handles and ends the browser. The profile folder then
stays on disk until the next sign-in deletes it.

### Limits

- A crash in the few milliseconds between the start of the browser and its assignment to the job is
  not covered by the job. No page has loaded at that point.
- The whole process must not use WebView2 for anything else during a sign-in, because the shim
  treats every new WebView2 child as its own.
- Deleting the profile can fail while an antivirus scans it. `profile_deleted` is then false.

## Browser policy

- Top-level pages must be `https://`. Frames can also use `about:`, `data:` and `blob:`.
- A popup opens in the same window. A sign-in that needs `window.opener` does not work.
- The callback navigation is cancelled and its URL is returned.
- Invalid certificates end the sign-in with `PC_ERR_TLS`.
- Permissions, downloads, other URI schemes, script dialogs, developer tools, context menus and
  web messages are off.

## Checks to run on Windows

Nothing in this folder has run on Windows yet. Check these before relying on it:

- It compiles with the flags of `build_smoke.ps1` for `x86_64-pc-windows-msvc`.
- A completed, a cancelled, a closed and a timed-out sign-in each leave no `msedgewebview2.exe`
  child, no `PlayCaddyWebView2-*` folder, and `residual_processes == 0`.
- Killing `playcaddy.exe` during a sign-in ends the browser, and the next sign-in deletes the folder.
- A run with `WEBVIEW2_USER_DATA_FOLDER` set returns `PC_ERR_DENIED`.
- A run with `%TEMP%` set to a short 8.3 path still works.
- Without `WebView2Loader.dll`, the run returns `PC_ERR_NOT_FOUND`.

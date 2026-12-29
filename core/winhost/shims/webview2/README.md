# WebView2 sign-in shim

Runs one store sign-in in a temporary WebView2 window and returns the callback URL, or what one of
four pinned store pages holds at the end (`pc_webview_capture`). Use it only for
stores that cannot sign in through the system browser and `playcaddy://auth/<provider>`. The API is
in `win_webview2.h`, and `playcaddy.winshim` (`core/winshim/webview.blood`) is its Blood side.

## Build

Add this to `core/winhost/shims/build_smoke.ps1` and to the app's `ffi` block:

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
   again, and only then counts what is left. `residual_processes` is that count, and at least 1
   when Windows could not list the processes or query a job. If it is not 0, the run fails and
   returns no callback.
5. The profile folder is deleted through open handles. Each entry must have the volume and file
   index that its parent's listing reported, so a folder that is swapped for a junction meanwhile is
   not entered. Junctions and symbolic links are deleted themselves, never followed.

A browser window that WebView2 delivers after teardown started is closed at once. If WebView2 never
answers, `WebView2Loader.dll` stays loaded until PlayCaddy exits, because WebView2 can still call
it.

If PlayCaddy crashes, Windows closes the job handles and ends the browser. The profile folder then
stays on disk until the next sign-in deletes it.

### Limits

- A crash in the few milliseconds between the start of the browser and its assignment to the job is
  not covered by the job. No page has loaded at that point.
- The whole process must not use WebView2 for anything else during a sign-in, because the shim
  treats every new WebView2 child as its own.
- Only navigations are checked against the callback prefix. A script on a store page that fetches
  the callback URL itself is not stopped.
- Deleting the profile can fail while an antivirus scans it. `profile_deleted` is then false.

## Browser policy

- Top-level pages must be `https://`. Frames can also use `about:`, `data:` and `blob:`.
- A popup opens in the same window. A sign-in that needs `window.opener` does not work.
- A popup whose own URL is the callback is dropped and does not complete the sign-in, because a
  third-party frame can open one. A popup to another `https://` page is still loaded, and a redirect
  from that page to the callback does count. The caller must therefore check the `state` value.
- A callback navigation is cancelled first, and its URL is returned only if WebView2 confirms that.
- Epic requires the exact launcher start address and a successful launcher user-agent override.
  The localhost callback is cancelled, never a permitted destination. Store rules drop popups.
- Other captures load their page at top level and read it once, when that navigation
  completed and the page is still the source: a fixed script for EA, PlayStation and Ubisoft, and
  the cookie manager for Battle.net. Cookies that cannot be written in a header
  are left out, and none at all is a failure.
- PlayStation and EA need two pages. After the store's account page, the landing navigation is
  cancelled. The message loop opens the session page in the same profile. EA's silent grant
  must match the full pinned query; the interactive landing token is not used.
- A callback in a frame is cancelled but not returned: a frame can be third-party content. A store
  that ends its sign-in inside a frame therefore times out.
- A cancelled sign-in never returns a callback, even if it was already captured.
- Invalid certificates end the sign-in with `PC_ERR_TLS`.
- Permissions, downloads, other URI schemes, script dialogs, developer tools, context menus and
  web messages are off.

## Checks without a browser

`capture_tests.c` includes `win_webview2.c` and drives its event handlers with fake COM objects. It
opens no window and uses no network. It is not part of the app. From this folder, on Windows:

    clang -std=c11 -Wall -Wextra -Werror -Wno-unused-function capture_tests.c ../platform/win_platform.c -o capture_tests.exe -luser32 -lgdi32 -lole32 -luuid -lwinhttp -lws2_32 -lcrypt32 -ladvapi32 -lshell32

It has only run under Wine, built for `x86_64-w64-mingw32`. `WV_SLOT` asserts every COM slot in use;
the slots and interface ids were compiled against `WebView2.h` from SDK 1.0.4443.33.

## Checks to run on Windows

Nothing in this folder has run on Windows yet. Check these before relying on it:

- It compiles with the flags of `build_smoke.ps1` for `x86_64-pc-windows-msvc`.
- A completed, a cancelled, a closed and a timed-out sign-in each leave no `msedgewebview2.exe`
  child, no `PlayCaddyWebView2-*` folder, and `residual_processes == 0`.
- Killing `playcaddy.exe` during a sign-in ends the browser, and the next sign-in deletes the
  folder.
- A junction placed inside the profile folder during a sign-in is deleted and its target is intact.
- A run with `WEBVIEW2_USER_DATA_FOLDER` set returns `PC_ERR_DENIED`.
- A run with `%TEMP%` set to a short 8.3 path still works.
- Each of the seven stores signs in with a real account, and its library request is accepted.
- Without `WebView2Loader.dll`, the run returns `PC_ERR_NOT_FOUND`.

# Store sign-in v1 — desktop and registered clients

**Status: protocol adapters, not live provider certification.** Xbox and EA have
built-in desktop routes. GOG and Epic need client authentication packaged with
the distribution. PlayStation has only the registered code adapter. Stock source
builds therefore do **not** have five working default sign-ins.

## Settings and lifetime

- **Iniciar sesión** runs one operation on the Settings worker, not the renderer.
  Only **Token manual** opens the masked editor. Steam keeps its separate fields.
  Plugins cannot initiate sign-in, choose a redirect or supply an exchange URL.
- The window has a five-minute limit, its own temporary profile and job
  containment. Only the top-level page can complete sign-in. Cancellation,
  timeout, leftover processes or a retained profile prevent exchange. Native
  callback and proof transport buffers are wiped. Redaction in Blood does not
  erase all runtime copies.
- A URL callback is cancelled before the page loads. The only body capture is
  Epic's HTTPS code page: match the navigation ID and successful completion,
  check the source before and after the fixed script, decode the JSON string,
  and close. A popup cannot supply that page. There is no general script API,
  cookie export or post-login request for a browser session credential.

## Desktop routes

| Provider | Top-level response | Exchange and sealed session |
| --- | --- | --- |
| Xbox | `https://login.live.com/oauth20_desktop.srf` fragment | POST XBL then XSTS with contract version 1; matching user hash, `uhs;ticket` and XSTS `NotAfter` |
| EA | `https://www.ea.com/` fragment | Bearer and required `expires_in` |
| GOG | `https://embed.gog.com/on_login_success` query code | GET `https://auth.gog.com/token` with percent-encoded query values; bearer and `expires_in` |
| Epic | `https://www.epicgames.com/id/api/redirect` JSON `authorizationCode` | Form POST with Basic client authentication requesting eg1; bearer and `expires_at` |
| PlayStation | No desktop default | Registered code adapter only, requesting JWT and `expires_in` |
| Ubisoft Connect, Battle.net | No exchange | Explicit **Token manual** only |

These desktop flows do not send a state nonce. Exact callback matching and an
isolated window are not equivalent to state or PKCE protection. Never accept a
registered-client callback on a desktop route or fall back after a failed grant.

For authorized desktop distributions, the signed executable can carry named
`RCDATA` resources `PLAYCADDY_GOG_CLIENT_AUTH` (client secret) and
`PLAYCADDY_EPIC_CLIENT_AUTH` (Base64 Basic payload, without the scheme), each
4–1024 printable ASCII bytes without whitespace, BOM or terminator. These are
**not environment variables**. A resource is readable by anyone with the binary;
it cannot keep a confidential secret. No credentials ship in the repository.
Missing resources stop the corresponding grant before the browser opens.

`PLAYCADDY_<PROVIDER>_CLIENT_ID` selects a separate registered public-client
route using `playcaddy://auth/<provider>` and fresh state. Xbox and EA use a
fragment; GOG, Epic and PlayStation use S256 PKCE and a form POST. The client
must support that redirect, grant and library permissions. A client ID alone
does not establish provider support. Prefer external authorization with PKCE
where supported ([RFC 8252](https://www.rfc-editor.org/rfc/rfc8252)).

## Network and persistence

Core pins HTTPS methods and endpoints independently of plugin API host grants.
WinHTTP uses Schannel, no redirects, a 10 s request timeout and a 64 KiB reply
limit. The transport preserves `Location` on redirects; these grants accept only
200 with a complete JSON object. No grant retries. Never log the full request
address: GOG query values include credentials.

The DPAPI envelope contains timestamps and the final session, not a code, refresh
token or intermediate XBL credential. Only successful atomic replacement
invalidates old handles. Settings re-reads sealed status before **Conectada**.
This confirms local persistence, not upstream access. **Sincronizar** remains
explicit. Disconnect removes the local session.

Before release, verify provider support, Windows C compilation, resource packaging,
protected readback after restart, library access, cancellation, profile deletion
and zero surviving browser processes with maintainer approval. VM tests use
synthetic credentials and replies; they cannot prove native or live behavior.

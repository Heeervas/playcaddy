# Store sign-in v1 — desktop and registered clients

**Status: protocol adapters, not live provider certification.** All seven
stores (Xbox, EA, GOG, Epic, PlayStation, Ubisoft Connect and Battle.net) have a
built-in desktop route behind **Iniciar sesión**. None has been tried with a
real account yet.

## Settings and lifetime

- **Iniciar sesión** runs one operation on the Settings worker, not the renderer.
  Only **Token manual**, an optional fallback, opens the masked editor. For
  Battle.net it takes a Cookie header. Steam keeps its separate fields.
  Plugins cannot initiate sign-in, choose a redirect or supply an exchange URL.
- The window has a five-minute limit, its own temporary profile and job
  containment. Only the top-level page can complete sign-in. Cancellation,
  timeout, leftover processes or a retained profile prevent exchange. Native
  callback and proof transport buffers are wiped. Redaction in Blood does not
  erase all runtime copies.
- A URL callback is cancelled before the page loads. Four stores end on a page
  that is read instead. `CAPTURE_RULES` in `win_webview2.c` and `AuthCapture` in
  `core/winshim/webview.blood` pin its store, start address, page and script;
  any other combination is refused. Match the navigation ID and successful
  completion, check the source before and after reading, and close. A popup
  cannot supply that page. There is no general script API or cookie export:
  cookies are read only for `https://account.battle.net`, after its sign-in.
- Only Epic's window changes the user agent, because Epic's captcha refuses
  applications that it does not know.

## Desktop routes

| Provider | Top-level response | Exchange and sealed session |
| --- | --- | --- |
| Xbox | `https://login.live.com/oauth20_desktop.srf` fragment | POST XBL then XSTS with contract version 1; matching user hash, `uhs;ticket` and XSTS `NotAfter` |
| EA | `https://www.ea.com/` fragment | Bearer and required `expires_in` |
| GOG | `https://embed.gog.com/on_login_success` query code | GET `https://auth.gog.com/token` with percent-encoded query values; bearer and `expires_in` |
| Epic | `https://www.epicgames.com/id/api/redirect` JSON `authorizationCode` | Form POST with Basic client authentication requesting eg1; bearer and `expires_at` |
| PlayStation | After Sony's sign-in, `https://www.playstation.com/` is cancelled and `https://ca.account.sony.com/api/v1/ssocookie` opened: JSON `npsso` | GET Sony's pinned authorize address with `Cookie: npsso=…`; `code` from the 302 `Location` of the mobile app, never followed; form POST with Basic client authentication requesting a JWT; bearer and `expires_in` |
| Ubisoft Connect | `https://connect.ubisoft.com/ready`, local storage `PRODloginData` | None. Only `ticket` is kept, until `expiration` or one day. Requests carry `Ubi_v1 t=…` and `Ubi-AppId` |
| Battle.net | `https://account.battle.net/overview` or `/`, cookies of that site | None. Requests to `account.battle.net` carry `Cookie`, not `Authorization`. The site states no lifetime: kept 30 days |

These desktop flows do not send a state nonce. Exact callback matching and an
isolated window are not equivalent to state or PKCE protection. Never accept a
registered-client callback on a desktop route or fall back after a failed grant.

GOG, Epic and PlayStation identify the client with the values of the stores' own
public programs, in `desktop_client` (`core/auth/stores.blood`). They are the same
in every copy of those programs and in the open-source launchers that use them
(PlayniteExtensions, Lutris, playnite-library-psn). They are not confidential and
belong to no user. The stores can change or revoke them.

A distributor with its own authorized GOG or Epic client can replace them: the
signed executable can carry named `RCDATA` resources `PLAYCADDY_GOG_CLIENT_AUTH` (client secret) and
`PLAYCADDY_EPIC_CLIENT_AUTH` (Base64 Basic payload, without the scheme), each
4–1024 printable ASCII bytes without whitespace, BOM or terminator. These are
**not environment variables**. A resource is readable by anyone with the binary;
it cannot keep a confidential secret. A packaged value wins over the built-in one.

`PLAYCADDY_<PROVIDER>_CLIENT_ID` selects a separate registered public-client
route using `playcaddy://auth/<provider>` and fresh state. Xbox and EA use a
fragment; GOG, Epic and PlayStation use S256 PKCE and a form POST. The client
must support that redirect, grant and library permissions. A client ID alone
does not establish provider support. Ubisoft and Battle.net have no registered
route, so an ID for them is ignored. Prefer external authorization with PKCE
where supported ([RFC 8252](https://www.rfc-editor.org/rfc/rfc8252)).

## Network and persistence

Core pins HTTPS methods and endpoints independently of plugin API host grants.
WinHTTP uses Schannel, no redirects, a 10 s request timeout and a 64 KiB reply
limit. WinHTTP adds no cookies of its own. The transport preserves `Location` on
redirects. Only Sony's code request takes a 302; every other grant accepts only
200 with a complete JSON object. No grant retries. Never log the full request
address: GOG query values include credentials.

The DPAPI envelope contains timestamps and the final session, not a code, refresh
token, `npsso`, Ubisoft remember-me ticket or intermediate XBL credential. Only successful atomic replacement
invalidates old handles. Settings re-reads sealed status before **Conectada**.
This confirms local persistence, not upstream access. **Sincronizar** remains
explicit. Disconnect removes the local session.

Before release, verify provider support, Windows C compilation, resource packaging,
protected readback after restart, library access, cancellation, profile deletion
and zero surviving browser processes with maintainer approval. VM tests use
synthetic credentials and replies; they cannot prove native or live behavior.

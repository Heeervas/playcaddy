# Store sign-in v1 — registered desktop clients

**Status: mock-tested protocol adapters, not live provider certification.** No client
registration ships with this tree. A distributor needs a public client registered
for PlayCaddy, its exact redirect and the required library permissions. Set
`PLAYCADDY_<PROVIDER>_CLIENT_ID` (uppercase slug) before starting PlayCaddy. This is a
public identifier, not a secret. Do not supply credentials from another app. If a
provider requires confidential client authentication, a different callback, an
external user agent or a first-party SDK, this adapter cannot complete that login.

## Settings and lifetime

- **Iniciar sesión** starts one Settings service operation. Only the explicit
  **Token manual** action opens the masked editor. Steam keeps its separate fields.
  Missing registrations and unsupported providers report the limitation in Spanish.
- The service worker, not the renderer, waits for WebView2 and exchange requests.
  Other commands on that worker wait too. The sign-in window has a five-minute
  limit, its own temporary profile and job containment. A popup or frame cannot
  deliver a callback. Cancellation, invalid state, leftover processes or a retained
  profile prevent exchange. Native callback and proof transport buffers are wiped;
  redaction in Blood is not a guarantee of erasure of all runtime copies.
- Only the exact top-level redirect `playcaddy://auth/<provider>` is accepted, with
  fresh state. No DOM scraping, cookie export or shared Basic credentials. The
  built-in browser is a fallback for providers that permit it. Prefer external
  authorization with PKCE where supported ([RFC 8252](https://www.rfc-editor.org/rfc/rfc8252)).

## Grant contracts

| Provider | Required response | Exchange and saved session |
| --- | --- | --- |
| Xbox | Registered token fragment | WinHTTP XBL then XSTS; matching user hash, `uhs;ticket` and XSTS `NotAfter` |
| EA | Registered token fragment | Bearer and `expires_in` |
| GOG | Authorization code with S256 PKCE | Form POST to GOG; bearer and `expires_in` |
| Epic | Authorization code with S256 PKCE | Form POST requesting eg1; bearer and `expires_at` |
| PlayStation | Authorization code with S256 PKCE | Form POST requesting JWT; bearer and `expires_in` |
| Ubisoft Connect, Battle.net | No configured exchange | Explicit manual action only |

Core pins complete POST URLs independently of plugin API host grants. WinHTTP
uses Schannel, no redirects, a 10 s request timeout and a 64 KiB reply limit.
Only a 200 response with a complete JSON object can succeed. No grant retries.
These are assumptions to verify with each provider, not claims that the provider
accepts public clients or issues a library-scoped token.

The existing DPAPI envelope contains the timestamp, expiration and final session,
not the authorization code, refresh token or intermediate XBL credential. Only
successful atomic replacement invalidates old handles. Settings re-reads the
sealed status before showing **Conectada**. This confirms local persistence,
not upstream access; **Sincronizar** remains explicit. Disconnect removes the
local session. No plugin can start an interactive login.

Before release, verify registered flows, protected readback after restart,
account-specific library access, cancellation, profile deletion and zero surviving
browser processes on Windows with maintainer approval. VM tests exercise the
broker, mock exchanges and envelope; filesystem and GUI journeys are native-only.

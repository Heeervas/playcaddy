# Security

## Report a vulnerability privately

For the current alpha, use [GitHub private vulnerability reporting](https://github.com/Heeervas/playcaddy/security/advisories/new) if available. If disabled, ask a maintainer to enable private reporting without posting the vulnerability details. Do not use a public issue or pull request for a disclosure.

Include the affected revision, Windows version, plugin and grants if applicable, impact and minimal steps using synthetic data. Remove credentials, tokens, private URLs, user paths, databases and personal screenshots. Wait for a coordinated fix before publishing details.

## Trust boundaries

- **Lua:** Plugins run out of process with restricted libraries. The host checks capabilities, approved network destinations and file scopes. There is no raw shell, socket or unrestricted filesystem API. Treat an escape or a grant bypass as a vulnerability.
- **Trusted workers:** External programs run with user privileges. Windows Job Objects help manage lifetime and resources; they are not a security sandbox. Run only workers you trust.
- **Secrets:** The Windows host uses per-user DPAPI protection for secret settings. Lua receives scoped handles rather than plaintext keys. The host attaches credentials only to permitted requests. DPAPI does not protect against arbitrary code running as the same user.
- **Focus and data:** Plugins must not open modal dialogs or take foreground focus. Background jobs report passively. Import reads snapshots only; linked media must be replaced atomically, not edited in place.

These are design requirements, not a security certification. See the [plugin protocol](docs/contracts/plugin-v1.md) for details and [alpha limitations](STATE.md) before testing.

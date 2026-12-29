# Meta Quest / Oculus PCVR Library

Discovers locally installed Meta Quest / Oculus PCVR games on Windows through brokered `fs.read` (`scope = "oculus"`).

## Local Discovery

`library.sync` and `oculus.sync` parse `<OculusLibrary>/Manifests/*.json` and `*.json.mini` manifests (`canonicalName`, `displayName`, `appId`, `launchFile`, `launchParameters`, `files`).

Games are keyed by their canonical `canonicalName` (and carry `product_id = appId` when present) so entries imported from Playnite never duplicate. Core runtime packages (`isCore: true`), redistributables, and `*_assets` DLC bundles are skipped cleanly. Direct VR launch actions include `launchFile` and `launchParameters`.

## Tests

From the repository root: `scripts/test.sh --plugins`.

See [LICENSE](LICENSE).

# Amazon Games Library

Discovers locally installed Amazon Games titles on Windows through brokered `fs.read` (`scope = "amazon"`).

## Local Discovery

`library.sync` and `amazon.sync` parse:

- `Fuel.json` inside installed Amazon Games directories (`ProductId`, `ProductTitle`, `Main.Command`, `Main.Args`, `Main.WorkingSubdirOverride`);
- `nile` `installed.json` arrays (`id`, `title`, `path`, `size`, optional `executable`);
- Amazon `GameInstallInfo` / local manifest JSON files.

Games are keyed by their canonical Amazon `ProductId` (e.g. `amzn1.adg.product.<uuid>`) so entries imported from Playnite never duplicate. When a safe local executable is declared, the plugin emits a direct `file` launch action; otherwise it falls back to `amazon-games://play/<id>`.

## Tests

From the repository root: `scripts/test.sh --plugins`.

See [LICENSE](LICENSE).

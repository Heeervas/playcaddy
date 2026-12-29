# Riot Client Library

Discovers locally installed Riot Games titles on Windows through brokered `fs.read` (`scope = "riot"`).

## Local Discovery

`library.sync` and `riot.sync` parse:

- `RiotClientInstalls.json` (`rc_live`, `rc_default`, `patchlines`, `associated_client`) to locate `RiotClientServices.exe`;
- `product_settings.yaml` and `*.product_install_settings.yaml` files (`product_id`, `patchline`, `product_install_full_path`, `product_install_root`).

Recognizes VALORANT (`valorant`), League of Legends (`league_of_legends`), Teamfight Tactics (`tft`), Legends of Runeterra (`bacon`), 2XKO (`lion`), and future Riot product slugs while excluding the Riot Client launcher itself. Emits `RiotClientServices.exe --launch-product=<id> --launch-patchline=<patchline>` launch actions.

## Tests

From the repository root: `scripts/test.sh --plugins`.

See [LICENSE](LICENSE).

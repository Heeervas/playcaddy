# itch.io Library

Discovers locally installed itch.io games on Windows through brokered `fs.read` (`scope = "itch"`).

## Local Discovery

`library.sync` and `itch.sync` parse:

- `.itch/receipt.json` receipts produced by `butler` / the itch.io desktop app (`game`, `verdict.candidates`, `verdict.totalSize`, `files`);
- exported butler `caves` / `installs` / `games` JSON snapshots.

Games are keyed by their canonical numeric itch.io `game.id`. Non-game classifications (`tool`, `assets`, `soundtrack`, `comic`, `book`) are skipped cleanly, and Windows launch executables are resolved from `verdict.candidates` (or a sole non-uninstaller top-level `.exe` in `files`).

## Tests

From the repository root: `scripts/test.sh --plugins`.

See [LICENSE](LICENSE).

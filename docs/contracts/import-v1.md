# Migration & Media Import Contract — Frozen v1

**Frozen v1** following Wave 1–6 implementation verification. The read-only migration, media ownership and reconciliation rules below remain binding.

## 1. Pipeline (One-Way, Read-Only on Playnite Source)
`Snapshot (closed Playnite or verified copy) → Extract (17 LiteDB DBs + ExtensionsData) → Normalize (Import v1 JSONL) → Stage (fresh SQLite + owned media root) → Reconcile → Atomic Publish`

- **Never write to Playnite's directory.**
- Preserve original Playnite game `GUID` (`legacy_guid`), store IDs, launch actions, platforms, genres, tags, categories, companies, series, features, regions, ratings, completion statuses, emulators, scanners, filter presets, and import exclusions.
- **Playtime rule:** Never blindly sum imported lifetime playtime and historical `GameActivity` sessions; store imported baseline playtime, historical sessions, and manual `playtime_adjustments` separately.

## 2. Media Ownership & Hardlink Safety (`58.62 GB` Measured)
- `library\files` (`2.04 GB`, 2,824 dirs) and `ExtraMetadata` (`55.44 GB`, 2,881 dirs):
  - Same-volume (`C:`): **NTFS hardlinks** by default for immutable media files (`0` extra GB; independent directory entries survive Playnite removal).
  - **Mandatory write invariant:** PlayCaddy NEVER edits linked media bytes in-place — any replacement writes a new temp file and atomically renames.
  - Cross-volume (`J:`) or `--copy` flag: full byte copy with size/identity verification.
- `ExtensionsData` (`1.14 GB`): ALWAYS deep-copied independently and parsed by per-plugin adapters (`GameActivity`, `SuccessStory`, `HowLongToBeat`, `ReviewViewer`, `Playlist`, `Listicles`, `CheckDlc`, `AnikiHelper`), preserving unrecognized files raw for future adapters.

## 3. Reconciliation Acceptance
- Emit structured `reconciliation.json`: source vs destination counts for all 17 DBs, GUID match rate, installed count, total playtime delta, media resolved vs missing, and orphan report.
- Zero unexplained missing games, GUIDs, or referenced media. Idempotent reruns produce `0` duplicates.

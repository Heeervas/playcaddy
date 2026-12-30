# PlayCaddy — current state

**Alpha · Wave 7 · 2026-12-28.** The [design brief](docs/change-brief.md) defines the targets. The coordinator integrates branches through `wheelsdown`. Maintainer approval is required for store sign-in experiments, remote machine access, visible UI sessions and publication.

## In this tree

- Blood `v0.0.25` with `pkg/ui` pinned to `anomalyco/blood@8a1f6ff2`, Windows C11 shims, SQLite and a separate .NET 8 importer. Earlier waves exercised snapshot import, reconciliation and media reuse on Windows.
- Desktop details, grid, list, lounge, fullscreen, filters, context menus, settings, theme editing and recoverable drafts. The redesign and plugin UI have had Linux exercises, not final Windows acceptance.
- The plugin host, cards, menus, jobs, credentials and network broker support 26 bundled package manifests (23 Lua, 3 TrustedWorkers). La Poda 3E is complete: 13 stores, 2 public sources and 11 optional plugins. Native Playnite media scans and list imports reuse the old plugin folders, stamps and game identities. Defaults v8 preserves manually installed copies and explicit opt-outs. Dossier relations, acquisition, moods, ordered lists, duplicate game review and grouping, duplicate metadata cleanup and the missing-art refresh scope are native. Local discovery covers Epic, GOG, EA and Steam. Library refresh, game session events and moving fullscreen previews are in the integration snapshot. Package presence does not imply a functioning upstream service.
- Core publishes the Flow search index. The [Flow Launcher plugin](flow-launcher-plugin/README.md) can search it while the app is closed.

## Open checks and blockers

- The integration owner must verify the combined video fixes, Windows C compilation against the SDK, native launch and plugin lifecycle. Offscreen captures cannot prove borderless behavior, controller input, focus retention or sustained 144 Hz frame pacing. Remeasure the final UI against the 120 MB private working set target.
- Store sign-in is pending. Battle.net, Ubisoft and PlayStation discovery remain incomplete. Ludusavi, Sunshine and Xbox require separate worker setup. Steam Trailers still needs live testing.
- Before publication, maintainers must sanitize remaining fixtures, validation notes and plugin comments, remove tracked bytecode and audit all release refs. The Steam Library and SteamGridDB test instructions still reference local-only helpers; use the [public plugin test workflow](CONTRIBUTING.md) instead.

See [validation gates](.agents/validation.md) and [recurring implementation issues](docs/SPOTTED-PATTERNS.md). `tasks/` is gitignored and local-only; task owners keep plans, raw measurements and review records there. The Wave 7 owner maintains the UI plan under `tasks/wave-7/`.

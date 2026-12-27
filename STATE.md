# PlayCaddy — Current State

- **Updated:** 2026-12-27
- **Authority:** Wave 0 (Spike 0) + full autonomous execution authorized by Alberto (2026-12-27); private GitHub repo `https://github.com/Heeervas/playcaddy` authorized (`origin`); `wheelsdown` landing queue active; maximum parallelism + `--fast` for Pi Astra authorized.
- **Functional Version:** `0.1.0-spike0` (`verifying_land`)
- **Primary Stack:** **Blood `v0.0.25`** (`x86_64-pc-windows-msvc`, `pkg/ui` pinned to `anomalyco/blood@8a1f6ff2cd1cddc17dabda696ec56e62a014d1c7`) + Windows C11 ABI shims (`shims/windows/`) + `.NET 8` one-time Playnite importer (`importer/`).
- **Active Task:** [tasks/spike-0/task.md](tasks/spike-0/task.md) (ready for final Astra XHigh `--fast` re-review and `wheelsdown` landing before Wave 1).
- **Design Brief:** [docs/change-brief.md](docs/change-brief.md)

## Current Capabilities & Verified Evidence
- **Completed & Verified on `pc-alberto` (`tasks/spike-0/evidence/spike0-receipts.md`):**
  - **Gate A (2K@144Hz D3D12 UI):** 2560×1440 (`2544×1353` physical), 100 distinct real Playnite covers, pre-blurred backdrop, DComp Acrylic toolbar, 3,412 virtualized games → **`p99 = 4.78 ms`, `0/240 > 6.9 ms`, `110.2 MB` post-scroll WS** (8× lower than Playnite's 884 MB), `457 ms` cold start (20 covers).
  - **Gate B (Windows C11 Shims + Interactive `--plugin-host`):** `0` warnings/errors under `-Wall -Wextra -Werror`; **45 checks** total in `smoke_shims.c` (12/12 SSRF targets strictly `PC_ERR_DENIED -16`, DPAPI, Job Object + hidden desktop `foreground stolen=0`, XInput, NTFS hardlinks, `playcaddy://` URI scheme, Media Foundation 200-cycle software + hardware D3D11 plateau PASS; outbound HTTPS HTTP 200/301 verified on unchanged `win_platform.c` prior to host `FortFirewallSvc` blocking newly-recompiled exe hash); interactive streaming NDJSON JSON-RPC 2.0 `--plugin-host` verified over live bidirectional pipes.
  - **Gate C (`.NET 8` Playnite Importer + C# ↔ Blood `bsqlite` Interchange):** **28/28 xUnit tests passed** (including SHA-256 content-equality republication, transactional publish rollback, and failed-rollback backup preservation); live read-only hardlink migration of Alberto's real **3,423-game** Playnite library passed Pass 1 + Pass 2 idempotency + Pass 3 (`0` errors, `guid_match_rate = 1`, exact 1:1 across all 17 LiteDB DBs); Blood `bsqlite` verified WAL + FTS5 (`rowid = games.id`) + `ROLLBACK` + `COMMIT`, read back cleanly from C# `Microsoft.Data.Sqlite`.
- **Deferred to W1/W3 Verification:** Live `pkg/audio` WASAPI mute, on-demand WebView2 teardown (`0` residual processes), game launch focus-return, physical controller test, and locale-independent `WorkingSetPrivate` counter in W1/W2 perf harness.

## Next Action
1. Commit Spike 0 fixes on `feat/spike-0`, run `wheelsdown land feat/spike-0 --check --json`, run final **Astra XHigh `--fast`** re-review, and land onto `main` + `origin/main` via `wheelsdown land feat/spike-0 --json`.
2. Initialize root `workspace.blood` and fan out **Wave 1 across 4 concurrent disjoint Git worktrees** (`2× Opus High + 2× Astra High --fast`).
- **SSH access note:** Windows OpenSSH ControlMaster socket at `/run/user/1000/playcaddy-win.sock` — always invoke sequentially (1 channel at a time) via `ssh -n -T` + `-InputFormat None` + `scp`-copied `.ps1` scripts. Local Linux `blood v0.0.25` at `~/.local/blood/blood` available for parallel worktree `check`/`lint`/VM tests.

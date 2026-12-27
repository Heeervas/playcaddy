# PlayCaddy — Current State

- **Updated:** 2026-12-27
- **Authority:** Wave 0 (Spike 0) + full autonomous execution authorized by Alberto (2026-12-27: *"Okay si, lo que quieras, si surgen dudas me vas preguntando"*). Keep repo local/private (no remote push without explicit grant).
- **Functional Version:** `0.0.0-spike0` (`building`)
- **Primary Stack:** Blood `v0.0.25` (`x86_64-pc-windows-msvc`); fallback Rust if Gate A or B hits an unrecoverable Blood blocker.
- **Active Task:** [tasks/spike-0/task.md](tasks/spike-0/task.md)
- **Design Brief:** [docs/change-brief.md](docs/change-brief.md)

## Current Capabilities & Gaps
- **Completed:**
  - Read-only audit of Alberto's portable Playnite (`C:\Users\Alberto\AppData\Local\Playnite`): 3,412 games (83 installed), ~884 MB idle RAM, 65 extension dirs (61 active, 3 disabled, 1 orphan), 58.62 GB media/metadata, `CustomNovaX` + `Aniki ReMake`.
  - 2-round 3-way architecture council (Neon High + Astra High + Opus High) + drift-guarded blueprint + `#change-brief`.
  - Local Git repo initialized; official Blood `v0.0.25` skill downloaded to `.agents/skills/blood/`.
- **In Progress (Wave 0 — Spike 0):**
  - **Toolchain setup (`pc-alberto`)**: Installing LLVM/Clang + `lld-link`, Windows 10/11 SDK / MSVC verification, and `blood-0.0.25-windows-x86_64.zip`.
  - **Gate C (LiteDB read-only export)**: `LiteDB.dll` loads cleanly in PowerShell 5.1; `dotnet` SDK present on `pc-alberto`; live `games.db` currently locked by running `Playnite.DesktopApp.exe`.
  - **Gate A (Blood `pkg/ui/win` + `bsqlite` + 3,412-cover grid @ 2K 144 Hz)**: Pending Windows toolchain completion.
  - **Gate B (Media Foundation MP4 + XInput + `pkg/audio` + Lua host isolation + WinHTTP + deep-link/WebView2)**: Pending Gate A.

## Blockers / Next Action
- **Next action:** Finish Windows toolchain check/install on `pc-alberto`, execute Gate C + Gate A + Gate B with raw receipts in `tasks/spike-0/evidence/`, then run cross-family independent review (**Astra XHigh**) before unlocking Wave 1 swarm.
- **SSH access note:** Windows OpenSSH ControlMaster socket at `/run/user/1000/playcaddy-win.sock` — always invoke sequentially via `ssh -n -T` + `-InputFormat None` + `scp`-copied `.ps1` scripts (never pipe stdin to `powershell -Command -` over Windows `sshd.exe`).

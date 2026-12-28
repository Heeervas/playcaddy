# Contributing to PlayCaddy

Start with the [build instructions](README.md#build-from-source) and [known gaps](STATE.md). For a bug, include the revision, OS, expected result and minimal reproduction with synthetic data. Report security issues [privately](SECURITY.md).

- Keep each change focused. Explain behavior changes, note what you tested and flag any unverified Windows behavior. Check [recurring issues](docs/SPOTTED-PATTERNS.md) before changing UI or plugin code.
- Respect the [v1 contracts](docs/contracts/). Keep each plugin self-contained; use the public broker rather than Core internals or another plugin's source. Document required grants and test refusals as well as successful calls.
- Keep background work cancellable and passive. No plugin windows, modal dialogs or focus changes. Never edit a Playnite source or modify linked media in place.
- Use synthetic fixtures. Do not commit credentials, home paths, hostnames, library exports, media, build outputs or proprietary assets. `tasks/` is private and ignored; don't link public instructions to files there.

## Before opening a pull request

Run `git diff --check` and inspect the staged diff. For script changes, run `bash -n` on each changed shell file. For Blood changes, use `blood check --frozen`, `blood lint --frozen` and focused `scripts/test.sh -k "test name"`. For Lua changes, use `scripts/test.sh --plugins`. Run full suites serially, never across simultaneous worktrees. See [validation](.agents/validation.md) for native and performance gates.

Use a topic branch. Maintainers integrate through the landing queue. Contributions are licensed under the [MIT license](LICENSE).

#!/usr/bin/env bash
# Every-commit gate: check, lint, dual-target IR build, and the whole VM suite in ONE shared store.
# In Blood v0.0.25+, `blood test <pkg>` also runs dependent workspace packages (SP-10), so splitting
# packages across multiple groups/stores re-runs `playcaddy.gui` 4x (1,237 runs for 511 unique tests)
# and defeats incremental verdict caching. A single `--db` store runs all unique tests once and reuses
# cached parsed/checked/verdict state across runs.
set -uo pipefail
cd "$(dirname "$0")/.."
blood=${BLOOD:-$(command -v blood || printf '%s' "$HOME/.local/blood/blood")}
stores=${XDG_CACHE_HOME:-$HOME/.cache}/playcaddy-test-stores/$(pwd | sha1sum | cut -c1-10)
skip=(--skip-tag db_native --skip-tag gui_native --skip-tag plugin_native --skip-tag lua_native)

# The compiled-in themes are the fallback for a damaged install; they must equal the shipped files.
python3 - <<'PY' || exit 1
import pathlib, sys
source = pathlib.Path("ui/theme-engine/builtin.blood").read_text()
stale = [p for p in sorted(pathlib.Path("themes").glob("*/theme.toml")) if p.read_text() not in source]
sys.exit(f"ui/theme-engine/builtin.blood is out of date for: {', '.join(map(str, stale))}" if stale else 0)
PY
# A store always tests the worktree that made it, whatever folder the command runs in. So each
# worktree has its own, also for a single test or the native ones:
#   scripts/test.sh -k "words of the test's name"     scripts/test.sh --native
# Worktrees share the machine and a run peaks near 2.6 GB, so every run takes one of two places,
# and only while 3 GB would stay free once the runs already going have grown to their full size.
# A single test waits for a place, not for somebody's whole suite.
mkdir -p "$stores"
places=$(dirname "$stores")
room_mb() {
  local free; free=$(awk '/^MemAvailable/ { print int($2 / 1024) }' /proc/meminfo)
  ps -C blood -o rss=,args= | awk -v free="$free" '/ test / { mb = $1 / 1024; if (mb < 2600) free -= 2600 - mb } END { print int(free) }'
}
in_place() {
  local start fd n run code since=$SECONDS
  while :; do
    exec {start}> "$places/start.lock"; flock "$start"
    if (( $(room_mb) > 6400 )); then
      for n in 1 2; do
        exec {fd}> "$places/place-$n.lock"
        if flock --nonblock "$fd"; then
          "$@" {fd}>&- {start}>&- & run=$!
          sleep 1; exec {start}>&-   # long enough for the next one to see this run
          wait "$run"; code=$?
          exec {fd}>&-; return "$code"
        fi
        exec {fd}>&-
      done
    fi
    exec {start}>&-
    (( SECONDS - since < 3600 )) || { echo "no place or memory for an hour ($(room_mb) MB of room)"; return 1; }
    sleep $((1 + RANDOM % 3))
  done
}
export BLOOD_CC=${BLOOD_CC:-$(command -v clang || printf '%s' /usr/lib64/rocm/llvm/bin/clang)}
# The plugins' own Lua tests, in the Lua of the app with its kit and its limits:   scripts/test.sh --plugins
if [[ "${1:-}" == --plugins ]]; then
  exec 8> "$stores/plugins.lock" && flock 8 || exit 1
  in_place "$blood" --db "$stores/plugins" test playcaddy.plugins --frozen --engine native --tag lua_native --timeout 280 8>&-
  exit
fi
if [[ "${1:-}" == -k || "${1:-}" == --native ]]; then
  exec 8> "$stores/${1#-}.lock" && flock 8 || exit 1
  if [[ "$1" == -k ]]; then in_place env BLOOD_TEST_VM=0 "$blood" --db "$stores/one" test --frozen --skip-tag lua_native -k "${2:?words of the test}" 8>&-; exit; fi
  in_place "$blood" --db "$stores/native" test playcaddy.app playcaddy.db playcaddy.jobs --frozen --engine native --tag db_native 8>&- \
    && in_place "$blood" --db "$stores/native" test playcaddy.gui --frozen --engine native --tag gui_native 8>&-
  exit
fi
# One suite per worktree at a time, reusing one warm incremental Blood store across check/lint/build/test.
# NOTE (Blood v0.0.25): omit `--engine` (with BLOOD_TEST_VM=0) so Blood uses automatic native execution
# AND enables incremental verdict caching (`k2-verdicts`). Explicit `--engine vm|native` disables verdict reuse.
exec 8> "$stores/suite.lock" && flock 8 || exit 1
SECONDS=0
"$blood" --db "$stores/all" check --frozen && "$blood" --db "$stores/all" lint --frozen && git diff --check || exit 1
# Whole-program access/worker_violation check via cached --dev build (replaces 600 MB cold release --emit ir).
in_place "$blood" --db "$stores/all" build --frozen --dev playcaddy.gui.main -o "$stores/playcaddy-dev" > "$stores/program.log" 2>&1 8>&- \
  || { grep -v 'advice lint' "$stores/program.log" | tail -20; echo "NOT BUILT: playcaddy.gui.main (--dev)" >&2; exit 1; }
rm -f "$stores/playcaddy-dev"
# Cross-target Windows IR check runs when Windows host/shim/FFI files changed (or PLAYCADDY_CHECK_WIN_IR=1).
need_win_ir=${PLAYCADDY_CHECK_WIN_IR:-0}
win_pat='^(core/winhost|core/winshim)/|^ui/app/(main|keys|links|web|video|children|window|capture)\.blood$|^ui/app/(feedback\.c|package\.blood)$'
if [[ "$need_win_ir" != 1 ]]; then
  if [[ -n "${WHEELSDOWN_BASE:-}" ]]; then
    diff_files=$(git diff --name-only "$WHEELSDOWN_BASE" HEAD) || { need_win_ir=1; diff_files=""; }
    if printf '%s\n' "$diff_files" | grep -qE "$win_pat"; then need_win_ir=1; fi
  else
    diff_files=$(git diff --name-only HEAD 2>/dev/null || true)
    if printf '%s\n' "$diff_files" | grep -qE "$win_pat"; then need_win_ir=1; fi
  fi
fi
if [[ "$need_win_ir" == 1 ]]; then
  in_place "$blood" --db "$stores/all" build --frozen playcaddy.gui.main --target x86_64-pc-windows-msvc --emit ir -o "$stores/program.ll" > "$stores/program.log" 2>&1 8>&- \
    || { grep -v 'advice lint' "$stores/program.log" | tail -20; echo "NOT BUILT: the program for x86_64-pc-windows-msvc" >&2; exit 1; }
  rm -rf "${stores:?}/program.ll"
fi
log=$(mktemp); trap 'rm -rf "$log"' EXIT
in_place env BLOOD_TEST_VM=0 "$blood" --db "$stores/all" test --frozen --timeout 120 "${skip[@]}" > "$log" 2>&1 8>&-
rc=$?
line=$(grep -o 'picked=.*' "$log" | tail -1)
echo "suite: ${line:-no summary, $(tail -1 "$log" | cut -c1-200)} (done at ${SECONDS} s)"
[[ "$rc" == 0 && "$line" == *"failed=0 skipped=0 refused=0"* ]] || { grep -v '^ok' "$log" | tail -50; exit 1; }
exit 0

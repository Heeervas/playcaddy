#!/usr/bin/env bash
# Every-commit gate: check and lint, then the whole VM suite in parallel groups.
# A Blood store runs one command at a time, so each group keeps its own store.
set -uo pipefail
cd "$(dirname "$0")/.."
blood=${BLOOD:-$(command -v blood || printf '%s' "$HOME/.local/blood/blood")}
stores=${XDG_CACHE_HOME:-$HOME/.cache}/playcaddy-test-stores/$(pwd | sha1sum | cut -c1-10)
skip=(--skip-tag db_native --skip-tag gui_native --skip-tag plugin_native --skip-tag lua_native)
groups=(
  "playcaddy.gui playcaddy.renderer playcaddy.components playcaddy.navigation"
  "playcaddy.fullscreen playcaddy.settings playcaddy.theme_editor"
  "playcaddy.desktop playcaddy.theme_engine playcaddy.activity_drawer playcaddy.locales playcaddy.app"
)
# Whatever is not named above runs in the last group, so nothing is skipped.
rest=()
while read -r dir; do
  name=$(sed -n 's/^ *name: "\(playcaddy[^"]*\)".*/\1/p' "$dir/package.blood" | head -1)
  [[ " ${groups[*]} " == *" $name "* ]] || rest+=("$name")
done < <(grep -o '"[a-z-]*/[a-z-]*"' workspace.blood | tr -d '"')
groups+=("${rest[*]}")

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
if [[ "${1:-}" == --plugins || "${1:-}" == --native ]]; then
  export BLOOD_CC=${BLOOD_CC:-$(command -v clang || printf '%s' /usr/lib64/rocm/llvm/bin/clang)}
fi
# The plugins' own Lua tests, in the Lua of the app with its kit and its limits:   scripts/test.sh --plugins
if [[ "${1:-}" == --plugins ]]; then
  exec 8> "$stores/plugins.lock" && flock 8 || exit 1
  in_place "$blood" --db "$stores/plugins" test playcaddy.plugins --frozen --engine native --tag lua_native --timeout 280 8>&-
  exit
fi
if [[ "${1:-}" == -k || "${1:-}" == --native ]]; then
  exec 8> "$stores/${1#-}.lock" && flock 8 || exit 1
  if [[ "$1" == -k ]]; then in_place "$blood" --db "$stores/one" test --frozen --engine vm --skip-tag lua_native -k "${2:?words of the test}" 8>&-; exit; fi
  in_place "$blood" --db "$stores/native" test playcaddy.app playcaddy.db playcaddy.jobs --frozen --engine native --tag db_native 8>&- \
    && in_place "$blood" --db "$stores/native" test playcaddy.gui --frozen --engine native --tag gui_native 8>&-
  exit
fi
"$blood" check --frozen && "$blood" lint --frozen && git diff --check || exit 1
# What only the finished program refuses is seen by no check and no test. Nothing in C is compiled here, so Windows' program
# is looked at too, without a Windows host. Run under in_place so parallel worktrees never stack IR builds into OOM.
for system in x86_64-unknown-linux-gnu x86_64-pc-windows-msvc; do
  in_place "$blood" --db "$stores/program" build --frozen playcaddy.gui.main --target "$system" --emit ir -o "$stores/program.ll" > "$stores/program.log" 2>&1 \
    || { grep -v 'advice lint' "$stores/program.log" | tail -20; echo "NOT BUILT: the program for $system" >&2; exit 1; }
  rm -rf "${stores:?}/program.ll" # 300 MB, in one file or in a folder of many
done
logs=$(mktemp -d); trap 'rm -rf "$logs"' EXIT
# One suite per worktree at a time: each group has its own store.
exec 8> "$stores/suite.lock" && flock 8 || exit 1
SECONDS=0
for i in "${!groups[@]}"; do
  mkdir -p "$stores/$i"
  # shellcheck disable=SC2086
  # A test takes a few seconds alone; with other suites and agents on this machine, ten times as long.
  { in_place "$blood" --db "$stores/$i" test ${groups[$i]} --frozen --engine vm --timeout 120 "${skip[@]}" > "$logs/$i" 2>&1 ; echo "$?" > "$logs/$i.rc"; echo "$SECONDS" > "$logs/$i.s"; } 8>&- &
done
wait
status=0
for i in "${!groups[@]}"; do
  # An empty log is a failure too; say how the group ended.
  line=$(grep -o 'picked=.*' "$logs/$i" | tail -1)
  echo "group $i: ${line:-no summary, $(tail -1 "$logs/$i" | cut -c1-200)} (done at $(cat "$logs/$i.s") s)"
  # Both must hold: a clean summary and a clean exit.
  [[ "$(cat "$logs/$i.rc")" == 0 && "$line" == *"failed=0 skipped=0 refused=0"* ]] || { status=1; grep -v '^ok' "$logs/$i" | tail -50; }
done
exit $status

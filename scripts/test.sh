#!/usr/bin/env bash
# Every-commit gate: check and lint, then the whole VM suite in parallel groups.
# A Blood store runs one command at a time, so each group keeps its own store.
set -uo pipefail
cd "$(dirname "$0")/.."
blood=${BLOOD:-$HOME/.local/blood/blood}
stores=${XDG_CACHE_HOME:-$HOME/.cache}/playcaddy-test-stores/$(pwd | sha1sum | cut -c1-10)
skip=(--skip-tag db_native --skip-tag gui_native --skip-tag plugin_native)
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
"$blood" check --frozen && "$blood" lint --frozen && git diff --check || exit 1
logs=$(mktemp -d); trap 'rm -rf "$logs"' EXIT
# A group peaks near 2.5 GB. Worktrees share the machine, so one suite runs at a time and only as
# many groups side by side as fit in free memory with 4 GB to spare; the others wait their turn.
mkdir -p "$stores"
exec 9> "$(dirname "$stores")/suite.lock" || exit 1
flock --nonblock 9 || { echo "waiting for another worktree's suite"; flock 9 || exit 1; }
SECONDS=0
free_mb=$(awk '/^MemAvailable/ { print int($2 / 1024) }' /proc/meminfo)
slots=$(( (free_mb - 4000) / 2600 )); (( slots > 0 )) || slots=1
for i in "${!groups[@]}"; do
  while (( $(jobs -rp | wc -l) >= slots )); do wait -n; done
  mkdir -p "$stores/$i"
  # shellcheck disable=SC2086
  { "$blood" --db "$stores/$i" test ${groups[$i]} --frozen --engine vm "${skip[@]}" > "$logs/$i" 2>&1 ; echo "$?" > "$logs/$i.rc"; echo "$SECONDS" > "$logs/$i.s"; } 9>&- &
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

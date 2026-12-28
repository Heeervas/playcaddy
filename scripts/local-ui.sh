#!/usr/bin/env bash
# Photograph this worktree's UI offscreen on this Linux machine: layout, text and data without the
# Windows host. Use win-ui.sh for Windows fonts, icons and artwork.
#   scripts/local-ui.sh shot SCENES OUTDIR DATADIR    build, replay SCENES on a copy of DATADIR's library
#   scripts/local-ui.sh again SCENES OUTDIR DATADIR   replay on the last build
# Needs the official wgpu-native v29 release unpacked in ~/.local/wgpu-native, and bubblewrap.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
wgpu=${PLAYCADDY_WGPU:-$HOME/.local/wgpu-native}
state=${XDG_CACHE_HOME:-$HOME/.cache}/playcaddy-local-ui/$(basename "$root")
mode=${1:?shot|again}; scenes=${2:?scenes file}; out=${3:?output folder}; data=${4:?folder with playcaddy.sqlite}
mkdir -p "$state" "$out"
exec 9> "$state/lock"; flock 9
# Blood takes wgpu's headers only from the system's own folders. The command sees them there; the system is not changed.
view() { bwrap --dev-bind / / --ro-bind "$wgpu/include" /usr/local/include --ro-bind "$wgpu/lib" /usr/local/lib --ro-bind "$wgpu/lib" /usr/local/lib64 "$@"; }

if [ "$mode" != again ]; then
  blood=${BLOOD:-$(command -v blood || printf '%s' "$HOME/.local/blood/blood")}
  (cd "$root" && view env BLOOD_CC="${BLOOD_CC:-$(command -v clang || printf '%s' /usr/lib64/rocm/llvm/bin/clang)}" "$blood" --db "$state/store" \
    build --frozen playcaddy.gui.main -o "$state/playcaddy-ui" 2>&1 | { grep -v 'advice lint' || true; } | tail -20)
fi
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
mkdir "$work/data" "$work/shots"; cp "$data/playcaddy.sqlite" "$work/data/"; tr -d '\r' < "$scenes" > "$work/shots/scenes.txt"
# No display: nothing can open on the desktop.
view timeout 240 env -u WAYLAND_DISPLAY -u DISPLAY BLOOD_UI_CLEARTYPE=0 "$state/playcaddy-ui" --data-dir "$work/data" --capture "$work/shots" 2>&1 || echo "CAPTURE_FAILED $?"
cp "$work"/shots/*.png "$out/" 2>/dev/null || true
missing=$(awk '$1 == "shot" { print $2 }' "$work/shots/scenes.txt" | while read -r name; do [ -e "$work/shots/$name.png" ] || printf '%s ' "$name"; done)
[ -z "$missing" ] || { echo "NOT PHOTOGRAPHED: $missing" >&2; exit 1; }

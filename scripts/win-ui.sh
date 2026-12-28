#!/usr/bin/env bash
# Build this worktree on the Windows PC and photograph its UI offscreen.
# One run at a time: callers may share a build store, GPU and SSH connection.
#   scripts/win-ui.sh build                 release build only
#   scripts/win-ui.sh shot SCENES OUTDIR    build, replay SCENES, fetch PNGs
#   scripts/win-ui.sh again SCENES OUTDIR   replay on the last build
#   scripts/win-ui.sh test PACKAGE          run its native tests tagged plugin_native, without a window
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
usage() {
  echo "${1:-Invalid arguments}" >&2
  echo 'Usage: scripts/win-ui.sh build | test PACKAGE | (shot|again) SCENES OUTDIR' >&2
  echo 'Set PLAYCADDY_WIN_HOST and PLAYCADDY_WIN_BUILD_DIR; shot/again also need PLAYCADDY_WIN_DATA. See README.md.' >&2
  exit 2
}

mode=${1:-}
package=
case "$mode" in
  build) [[ $# == 1 ]] || usage ;;
  test) [[ $# == 2 && $2 =~ ^[a-zA-Z0-9_.-]+$ ]] || usage; package=$2 ;;
  shot|again) [[ $# == 3 && -n $2 && -n $3 ]] || usage ;;
  *) usage ;;
esac
host=${PLAYCADDY_WIN_HOST:-}
[[ -n $host && $host != -* && $host != *[[:space:]]* ]] || usage 'Set PLAYCADDY_WIN_HOST to an SSH destination.'
# These paths are used by both scp and remote shell commands. Require a dedicated
# drive-local directory, not a root, wildcard or relative path through a parent.
win_dir() {
  local path=${!1:-}
  path=${path//\\//}
  path=${path%/}
  if [[ ! $path =~ ^[A-Za-z]:/[-[:alnum:]_./\ ]+$ || $path == *'//'* || $path/ == *'./'* || $path/ == *' /'* ]]; then
    usage "Set $1 to an absolute Windows directory; see examples in README.md."
  fi
  printf '%s' "$path"
}
fbase=$(win_dir PLAYCADDY_WIN_BUILD_DIR)
base=${fbase//\//\\}
if [[ $mode == shot || $mode == again ]]; then
  data=$(win_dir PLAYCADDY_WIN_DATA)
  data=${data//\//\\}
fi
ssh_opts=(-o BatchMode=yes)
if [[ -n ${PLAYCADDY_WIN_SOCK:-} ]]; then
  ssh_opts+=(-o "ControlPath=$PLAYCADDY_WIN_SOCK")
fi
profile=${PLAYCADDY_UI_PROFILE:-release}   # dev builds faster; judge speed and memory on release only
[[ $profile == release || $profile == dev ]] || usage 'PLAYCADDY_UI_PROFILE must be release or dev.'
exec 9>"${XDG_RUNTIME_DIR:-/tmp}/playcaddy-win-ui.lock"
flock -w 5400 9 || { echo "Windows build slot busy for 90 min" >&2; exit 75; }

run() { ssh -n -T "${ssh_opts[@]}" "$host" "powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"$1\""; }
put() { scp -q "${ssh_opts[@]}" "$1" "$host:$2"; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

if [ "$mode" != again ]; then
  (cd "$root" && git ls-files -zco --exclude-standard -- core ui themes plugins tests workspace.blood package.lock package.blood ':(exclude)*.pyc' \
    | while IFS= read -r -d '' f; do if [ -e "$f" ]; then printf '%s\0' "$f"; fi; done | tar -cf "$tmp/src.tar" --null -T -)
  cat > "$tmp/build.ps1" <<PS
\$ErrorActionPreference = 'Stop'
\$env:BLOOD_PKG_CACHE = '$base\pkg-cache\pkgs'; \$env:BLOOD_OFFLINE = '1'
\$blood = (Get-Command blood -ErrorAction Stop).Source
Remove-Item '$base\repo' -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force '$base\repo' | Out-Null
tar -xf '$base\src.tar' -C '$base\repo'
Set-Location '$base\repo'
\$ErrorActionPreference = 'Continue'
\$t = Get-Date
if ('$package') {
  & \$blood --db '$base\blood-store' test '$package' --frozen --engine native --tag plugin_native 2>&1 | Out-String -Width 220 | Write-Output
  if (\$LASTEXITCODE -eq 0) { Write-Output 'BUILD_OK tests' }
  exit \$LASTEXITCODE
}
Remove-Item '$base\playcaddy-ui.exe' -Force -ErrorAction SilentlyContinue
& \$blood --db '$base\blood-store' build --frozen --$profile playcaddy.gui.main -o '$base\playcaddy-ui.exe' 2>&1 | Out-String -Width 220 | Write-Output
if (\$LASTEXITCODE -ne 0) { exit \$LASTEXITCODE }
Write-Output ("BUILD_OK {0:N1}s" -f ((Get-Date) - \$t).TotalSeconds)
PS
  put "$tmp/src.tar" "$fbase/src.tar"; put "$tmp/build.ps1" "$fbase/ui-build.ps1"
  run "$base\\ui-build.ps1" | tee "$tmp/build.log"
  grep -q '^BUILD_OK' "$tmp/build.log" || exit 1
fi
[[ "$mode" == build || "$mode" == test ]] && exit 0

scenes=${2:?scenes file}; out=${3:?output folder}; mkdir -p "$out"
args=${PLAYCADDY_UI_ARGS:-}
args=${args//\'/\'\'}  # Escape literal quotes in PowerShell's single-quoted argument list.
cat > "$tmp/shot.ps1" <<PS
\$out = '$base\ui-shots'
Get-ChildItem \$out -Filter *.png -ErrorAction SilentlyContinue | Remove-Item -Force
Set-Location '$base\repo'
\$p = Start-Process '$base\playcaddy-ui.exe' -ArgumentList '--data-dir "$data" --capture "$base\ui-shots" $args' -NoNewWindow -PassThru -RedirectStandardOutput "\$out\out.txt" -RedirectStandardError "\$out\err.txt"
\$null = \$p.Handle
\$peak = 0; \$last = 0; \$end = (Get-Date).AddSeconds(240)
while (-not \$p.WaitForExit(1000)) {
  \$c = Get-CimInstance Win32_PerfRawData_PerfProc_Process -Filter "IDProcess=\$(\$p.Id)" -ErrorAction SilentlyContinue
  if (\$c -and \$c.WorkingSetPrivate -gt \$peak) { \$peak = \$c.WorkingSetPrivate }
  if (\$c) { \$last = \$c.WorkingSetPrivate }
  if ((Get-Date) -gt \$end) { \$p.Kill(); Write-Output 'CAPTURE_TIMEOUT'; break }
}
Get-Content "\$out\out.txt", "\$out\err.txt"
Write-Output "CAPTURE_EXIT \$(\$p.ExitCode) private_mb peak=\$([math]::Round(\$peak/1MB)) last=\$([math]::Round(\$last/1MB))"
Remove-Item "\$out\shots.tar" -ErrorAction SilentlyContinue
if (Get-ChildItem \$out -Filter *.png) { tar -cf "\$out\shots.tar" -C \$out --exclude=*.tar --exclude=*.txt . }
PS
ssh -n -T "${ssh_opts[@]}" "$host" "cmd /c if not exist \"$base\\ui-shots\" mkdir \"$base\\ui-shots\""
put "$scenes" "$fbase/ui-shots/scenes.txt"; put "$tmp/shot.ps1" "$fbase/ui-shot.ps1"
run "$base\\ui-shot.ps1"
scp -q "${ssh_opts[@]}" "$host:$fbase/ui-shots/shots.tar" "$tmp/" && tar -xf "$tmp/shots.tar" -C "$out" && ls "$out"/*.png
# A run that stopped halfway is a failure, however good the photographs it left.
tar -tf "$tmp/shots.tar" > "$tmp/list" 2>/dev/null || true
missing=$(tr -d '\r' < "$scenes" | awk '$1 == "shot" { print $2 }' | while read -r name; do
  grep -qxE "(\./)?$name\.png" "$tmp/list" || printf '%s ' "$name"; done)
[ -z "$missing" ] || { echo "NOT PHOTOGRAPHED: $missing" >&2; exit 1; }

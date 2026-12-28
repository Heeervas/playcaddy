#!/usr/bin/env bash
# Build this worktree on the Windows PC and photograph its UI offscreen.
# One run at a time: every caller shares one SSH channel, build store and GPU.
#   scripts/win-ui.sh build                 check + release build only
#   scripts/win-ui.sh shot SCENES OUTDIR    build, replay SCENES, fetch PNGs
#   scripts/win-ui.sh again SCENES OUTDIR   replay on the last build
#   scripts/win-ui.sh test PACKAGE          run its native tests tagged plugin_native, without a window
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
host=${PLAYCADDY_WIN:-Alberto@pc-alberto}
sock=${PLAYCADDY_WIN_SOCK:-/run/user/$(id -u)/playcaddy-win.sock}
base='C:\Users\Alberto\playcaddy-build'
fbase='C:/Users/Alberto/playcaddy-build'
data=${PLAYCADDY_WIN_DATA:-'C:\Users\Alberto\playcaddy-spike0\real-import-test'}
mode=${1:?build|shot|again|test}
package=; [ "$mode" != test ] || package=${2:?package}
profile=${PLAYCADDY_UI_PROFILE:-release}   # dev builds faster; judge speed and memory on release only
exec 9>"${XDG_RUNTIME_DIR:-/tmp}/playcaddy-win-ui.lock"
flock -w 5400 9 || { echo "Windows build slot busy for 90 min" >&2; exit 75; }

run() { ssh -n -T -S "$sock" -o BatchMode=yes "$host" "powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $1"; }
put() { scp -q -o ControlPath="$sock" -o BatchMode=yes "$1" "$host:$2"; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

if [ "$mode" != again ]; then
  (cd "$root" && git ls-files -co --exclude-standard -- core ui shims themes plugins tests workspace.blood package.lock package.blood \
    | while read -r f; do [ -e "$f" ] && printf '%s\n' "$f"; done | tar -cf "$tmp/src.tar" -T -)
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
cat > "$tmp/shot.ps1" <<PS
\$out = '$base\ui-shots'
Get-ChildItem \$out -Filter *.png -ErrorAction SilentlyContinue | Remove-Item -Force
Set-Location '$base\repo'
\$p = Start-Process '$base\playcaddy-ui.exe' -ArgumentList '--data-dir "$data" --capture "$base\ui-shots" ${PLAYCADDY_UI_ARGS:-}' -NoNewWindow -PassThru -RedirectStandardOutput "\$out\out.txt" -RedirectStandardError "\$out\err.txt"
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
ssh -n -T -S "$sock" -o BatchMode=yes "$host" "cmd /c if not exist $base\\ui-shots mkdir $base\\ui-shots"
put "$scenes" "$fbase/ui-shots/scenes.txt"; put "$tmp/shot.ps1" "$fbase/ui-shot.ps1"
run "$base\\ui-shot.ps1"
scp -q -o ControlPath="$sock" -o BatchMode=yes "$host:$fbase/ui-shots/shots.tar" "$tmp/" && tar -xf "$tmp/shots.tar" -C "$out" && ls "$out"/*.png
# A run that stopped halfway is a failure, however good the photographs it left.
tar -tf "$tmp/shots.tar" > "$tmp/list" 2>/dev/null || true
missing=$(tr -d '\r' < "$scenes" | awk '$1 == "shot" { print $2 }' | while read -r name; do
  grep -qxE "(\./)?$name\.png" "$tmp/list" || printf '%s ' "$name"; done)
[ -z "$missing" ] || { echo "NOT PHOTOGRAPHED: $missing" >&2; exit 1; }

# Builds and runs the shim smoke test. Works in Windows PowerShell 5.1.
#
#   .\build_smoke.ps1 -Mp4 C:\path\VideoMicrotrailer.mp4
#   .\build_smoke.ps1 -BuildOnly
#
# Exit code: 0 when everything passed, otherwise the exit code of clang or of the smoke test.
param(
    [string]$Mp4 = "",
    [string]$Url = "https://api.github.com/zen",
    [int]$Iterations = 100,
    [string]$Clang = "",
    # For example 10.0.19041.0. Empty lets clang pick the newest installed SDK.
    [string]$WindowsSdkVersion = "",
    [switch]$BuildOnly
)

$ErrorActionPreference = "Stop"

if (-not $Clang) {
    $found = Get-Command clang.exe -ErrorAction SilentlyContinue
    if ($found) {
        $Clang = $found.Source
    } else {
        $Clang = Join-Path $env:ProgramFiles "LLVM\bin\clang.exe"
    }
}
if (-not (Test-Path -LiteralPath $Clang)) {
    Write-Output "clang.exe was not found. Install LLVM or pass -Clang <path>."
    exit 2
}

$buildDir = Join-Path $PSScriptRoot "build"
$exe = Join-Path $buildDir "smoke_shims.exe"
New-Item -ItemType Directory -Force -Path $buildDir | Out-Null

$sources = @(
    "smoke_shims.c",
    "platform\win_platform.c",
    "controller\win_xinput.c",
    "media-foundation\win_mf_video.c"
) | ForEach-Object { Join-Path $PSScriptRoot $_ }

$libraries = @(
    "kernel32", "user32", "advapi32", "winhttp", "ws2_32", "crypt32", "ole32",
    "mfuuid", "dxguid", "winmm"
) | ForEach-Object { "-l$_" }

$compileArgs = @(
    "--target=x86_64-pc-windows-msvc",
    "-std=c11", "-O2", "-Wall", "-Wextra", "-Werror",
    "-D_WIN32_WINNT=0x0A00"
)
if ($WindowsSdkVersion) {
    $compileArgs += @("-Xmicrosoft-windows-sdk-version", $WindowsSdkVersion)
}
$webviewArgs = $compileArgs + @(
    "-c", (Join-Path $PSScriptRoot "webview2\win_webview2.c"),
    "-o", (Join-Path $buildDir "win_webview2.obj")
)
$clangArgs = $compileArgs + @("-fuse-ld=lld", "-o", $exe) + $sources + $libraries

& $Clang --version
Write-Output "clang $($webviewArgs -join ' ')"
& $Clang $webviewArgs
if ($LASTEXITCODE -ne 0) {
    exit $LASTEXITCODE
}
Write-Output "clang $($clangArgs -join ' ')"
& $Clang $clangArgs
if ($LASTEXITCODE -ne 0) {
    exit $LASTEXITCODE
}
Write-Output "Built $exe"
$discord = Join-Path $buildDir "discord_ipc_smoke.exe"
$discordArgs = $compileArgs + @("-fuse-ld=lld", "-o", $discord, (Join-Path $PSScriptRoot "discord_ipc_smoke.c"), "-lkernel32")
& $Clang $discordArgs
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
if ($BuildOnly) {
    exit 0
}

& $discord
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

$smokeArgs = @("--url", $Url, "--iterations", "$Iterations")
if ($Mp4) {
    $smokeArgs += @("--mp4", $Mp4)
}
& $exe $smokeArgs
exit $LASTEXITCODE

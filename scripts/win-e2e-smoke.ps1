# Run from 64-bit Windows PowerShell against a staged release, never a live profile.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InstallDir,
    [Parameter(Mandatory)][string]$BenchDataDir,
    [string]$BuildDir,
    [string]$RepoDir,
    [switch]$Interactive
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-DirectoryPath([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force
    if ($item -isnot [IO.DirectoryInfo]) { throw 'Expected an existing directory' }
    return $item.FullName
}

function Assert-BenchCopy([string]$Path) {
    # --bench opens a writable library. Require explicit opt-in even for custom profiles.
    if ($Path -notmatch '^[A-Za-z]:\\.+') { throw 'Use a local, non-root benchmark directory' }
    $dir = [IO.DirectoryInfo]::new($Path)
    $live = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'PlayCaddy'
    $default = Join-Path $env:LOCALAPPDATA 'PlayCaddy'
    while ($null -ne $dir) {
        if ($dir.FullName -in @($live, $default) -or ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Live profile or redirected benchmark path refused'
        }
        $dir = $dir.Parent
    }
    foreach ($name in '.playcaddy-bench', 'playcaddy.sqlite', 'playcaddy.sqlite-wal', 'playcaddy.sqlite-shm') {
        $file = Join-Path $Path $name
        if ($name -like 'playcaddy.sqlite-*' -and !(Test-Path -LiteralPath $file)) { continue }
        if (!(Test-Path -LiteralPath $file -PathType Leaf)) { throw "Missing $name in disposable copy" }
        $item = Get-Item -LiteralPath $file -Force
        if ($item.LinkType -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Linked benchmark files refused'
        }
    }
}

function Assert-Loader([string]$Path) {
    if (!(Test-Path -LiteralPath $Path -PathType Leaf)) { throw 'Missing WebView2Loader.dll' }
    $sig = Get-AuthenticodeSignature -LiteralPath $Path
    if ($sig.Status -ne 'Valid' -or !$sig.SignerCertificate -or
        $sig.SignerCertificate.Subject -notmatch '(^|, )O=Microsoft Corporation(,|$)') {
        throw 'Invalid or non-Microsoft loader signature'
    }
    $reader = [IO.BinaryReader]::new([IO.File]::OpenRead($Path))
    try {
        if ($reader.ReadUInt16() -ne 0x5A4D) { throw 'Missing MZ header' }
        $reader.BaseStream.Position = 0x3C
        $offset = $reader.ReadUInt32()
        $reader.BaseStream.Position = $offset
        if ($reader.ReadUInt32() -ne 0x4550 -or $reader.ReadUInt16() -ne 0x8664) {
            throw 'Expected an x64 PE loader'
        }
    } finally { $reader.Dispose() }
}

function Assert-WebViewRuntime([string]$Loader) {
    $key = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}'
    $app = Join-Path ${env:ProgramFiles(x86)} 'Microsoft\EdgeWebView\Application'
    $version = if (Test-Path -LiteralPath $key) {
        Get-ItemPropertyValue -LiteralPath $key -Name pv -ErrorAction SilentlyContinue
    }
    if ((!$version -or $version -eq '0.0.0.0') -and !(Test-Path -LiteralPath $app -PathType Container)) {
        throw 'EdgeWebView runtime not found'
    }
    # The winshim contract tests use a mock. Ask the actual signed loader too.
    Add-Type -Namespace Smoke -Name WebView -MemberDefinition @"
[System.Runtime.InteropServices.DllImport(@"$Loader", ExactSpelling=true)]
public static extern int GetAvailableCoreWebView2BrowserVersionString(System.IntPtr folder, out System.IntPtr version);
"@
    $ptr = [IntPtr]::Zero
    try {
        $hr = [Smoke.WebView]::GetAvailableCoreWebView2BrowserVersionString([IntPtr]::Zero, [ref]$ptr)
        if ($hr -ne 0 -or ![Runtime.InteropServices.Marshal]::PtrToStringUni($ptr)) {
            throw 'The packaged loader could not resolve the runtime'
        }
    } finally { [Runtime.InteropServices.Marshal]::FreeCoTaskMem($ptr) }
}

function Invoke-NativeTests([string[]]$Selection) {
    $PSNativeCommandUseErrorActionPreference = $false # inspect Blood's structured refusal on exit 2
    $report = & blood test @Selection --json | Out-String
    $code = $LASTEXITCODE
    $run = $report | ConvertFrom-Json
    # 0.0.25 matches titles, not filenames. Only a proven empty selection may switch selectors.
    if ($code -eq 2 -and $Selection[0] -eq 'core/winshim' -and $run.executed -eq 0 -and
        $run.refused -eq 1 -and $run.refusals[0].why -eq 'no matching tests' -and $run.refusals[0].name -eq 'webview') {
        Write-Host 'No webview titles; selecting webview_tests.blood directly'
        Invoke-NativeTests @('core/winshim/webview_tests.blood', '--frozen', '--engine', 'native')
        return
    }
    if ($code -ne 0 -or !$run.ok -or $run.executed -lt 1 -or $run.passed -ne $run.executed -or
        $run.skipped -or $run.refused -or $run.failed) { throw "Blood test selection failed (exit $code)" }
    Write-Host "PASS $($Selection[0]) native tests: $($run.passed)"
}

function Invoke-Candidate([string]$Arguments, [switch]$Measure) {
    # Drain both pipes concurrently even for GUI builds; never depend on shell exit semantics.
    $process = [Diagnostics.Process]::new()
    $process.StartInfo.FileName = $exe
    $process.StartInfo.WorkingDirectory = $InstallDir
    $process.StartInfo.Arguments = $Arguments
    $process.StartInfo.UseShellExecute = $false
    $process.StartInfo.RedirectStandardOutput = $true
    $process.StartInfo.RedirectStandardError = $true
    $process.StartInfo.CreateNoWindow = $true
    $started = $false
    $peak = 0L
    try {
        $started = $process.Start()
        if (!$started) { throw 'Process did not start' }
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        $clock = [Diagnostics.Stopwatch]::StartNew()
        while (!$process.WaitForExit(20)) {
            if ($clock.Elapsed.TotalSeconds -gt 120) { throw 'Process timed out' }
            if ($Measure) {
                $sample = Get-CimInstance Win32_PerfRawData_PerfProc_Process -Filter "IDProcess=$($process.Id)" -OperationTimeoutSec 5
                if ($sample -and $sample.WorkingSetPrivate -gt $peak) { $peak = $sample.WorkingSetPrivate }
            }
        }
        if ($process.ExitCode -ne 0) { throw "PlayCaddy exited $($process.ExitCode)" }
        if (!$stdout.Wait(5000) -or !$stderr.Wait(5000)) { throw 'Unclosed output pipes' }
        if ($Measure) {
            # Include the app's own samples, in bytes, even on runs shorter than a CIM poll.
            $samples = [regex]::Matches($stderr.Result, '(?m)^MEM_TRACE \S+ .*?\bprivate_working_set_bytes=([0-9]+)(?=\s|$)')
            if ($samples.Count -lt 2) { throw 'Missing database or window memory trace' }
            foreach ($sample in $samples) {
                $bytes = [long]$sample.Groups[1].Value
                if ($bytes -le 0) { throw 'Private working set unavailable' }
                if ($bytes -gt $peak) { $peak = $bytes }
            }
            if ($peak -gt 120MB) { throw "Private working set $peak bytes exceeds 120 MiB" }
            Write-Host "PASS sampled peak private working set: $peak bytes"
        }
        return $stdout.Result
    } finally {
        if ($started -and !$process.HasExited) {
            $process.Kill()
            $null = $process.WaitForExit(5000)
        }
        $process.Dispose()
    }
}

function Assert-Frames([string]$OutputText, [bool]$Headless) {
    $reports = [regex]::Matches($OutputText, '(?m)^PLAYCADDY_BENCH .+$')
    if ($reports.Count -ne 1) { throw 'Expected one benchmark report' }
    $fields = @{}
    foreach ($pair in ($reports[0].Value.Trim() -split '\s+' | Select-Object -Skip 1)) {
        $key, $value = $pair -split '=', 2
        $fields.Add($key, $value)
    }
    if ($fields.headless -ne $Headless.ToString() -or $fields.measured -ne '60' -or $fields.games -notmatch '^[1-9][0-9]*$') {
        throw 'Wrong benchmark mode, frame count or empty profile'
    }
    if (!$Headless -and $fields.phys -ne '2560x1440') { throw 'Expected a 2560x1440 GPU benchmark' }
    foreach ($key in 'p99_us', 'loop_p99_us') {
        if ($fields[$key] -notmatch '^[1-9][0-9]*$' -or [long]$fields[$key] -gt 6900) {
            throw "Missing or out-of-budget $key (limit 6900 us)"
        }
        Write-Host "PASS $key=$($fields[$key])"
    }
}

try {
    $stage = 'Windows x64 and disposable profile'
    if ($env:OS -ne 'Windows_NT' -or ![Environment]::Is64BitProcess) { throw 'Use 64-bit Windows PowerShell' }
    $BenchDataDir = (Get-DirectoryPath $BenchDataDir).TrimEnd('\')
    Assert-BenchCopy $BenchDataDir
    Write-Host "PASS $stage"

    $stage = 'package integrity'
    $InstallDir = Get-DirectoryPath $InstallDir
    $exe = Join-Path $InstallDir 'PlayCaddy.exe'
    if (!(Test-Path -LiteralPath $exe -PathType Leaf)) { throw 'Missing PlayCaddy.exe' }
    $loader = Join-Path $InstallDir 'WebView2Loader.dll'
    Assert-Loader $loader
    Write-Host 'PASS PlayCaddy.exe and signed x64 WebView2Loader.dll'
    if ($PSBoundParameters.ContainsKey('BuildDir')) {
        $stage = 'duplicate executables'
        $build = Get-DirectoryPath $BuildDir
        $extra = Get-ChildItem -LiteralPath $build -Recurse -Force -File -Filter 'PlayCaddy*.exe' |
            Where-Object { $_.FullName -ne $exe }
        if ($extra) { throw 'Stray PlayCaddy executables in build output' }
        Write-Host 'PASS no stray PlayCaddy executables'
    }

    $stage = 'WebView2 runtime'
    Assert-WebViewRuntime $loader
    Write-Host "PASS $stage"
    $stage = 'CLI help'
    $helpText = Invoke-Candidate '--help'
    foreach ($option in '--data-dir', '--uri', '--headless', '--bench', '--capture') {
        if (!$helpText.Contains($option)) { throw "Missing option $option" }
    }
    Write-Host "PASS $stage"

    if ($PSBoundParameters.ContainsKey('RepoDir')) {
        $stage = 'native WebView tests'
        Push-Location -LiteralPath (Get-DirectoryPath $RepoDir)
        try {
            Invoke-NativeTests @('core/winshim', '--frozen', '--engine', 'native', '-k', 'webview')
            $stage = 'native WAL refresh'
            Invoke-NativeTests @('core/app', '--frozen', '--engine', 'native', '--tag', 'db_native', '-k', 'pr16b')
        } finally { Pop-Location }
    }

    $stage = '144 Hz benchmark and private RAM'
    $mode = if ($Interactive) { '' } else { '--headless' }
    $report = Invoke-Candidate "--data-dir `"$BenchDataDir`" $mode --bench 60 --mem-trace" -Measure
    Assert-Frames $report (!$Interactive)
    Write-Host "PASS $stage"
    exit 0
} catch {
    # Do not echo paths or arbitrary process output from system exceptions.
    $reason = if ($_.Exception.GetType() -eq [System.Management.Automation.RuntimeException]) {
        $_.Exception.Message
    } else { $_.Exception.GetType().Name }
    Write-Host "FAIL ${stage}: $reason"
    exit 1
}

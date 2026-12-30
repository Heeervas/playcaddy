# Build a new, profile-free share from a source checkout and staged x64 binaries.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$RepoDir,
    [Parameter(Mandatory)][string]$StageExe,
    [Parameter(Mandatory)][string]$WebView2Dll,
    [Parameter(Mandatory)][string]$OutDir,
    [string]$ZipPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Read the PE resource directory, not the shell's resized or default icon.
function Get-ResourceChildren([IO.BinaryReader]$Reader, [long]$Offset) {
    $Reader.BaseStream.Position = $Offset + 12
    $named = $Reader.ReadUInt16()
    $count = $Reader.ReadUInt16()
    $Reader.BaseStream.Position += 8 * $named
    $children = @{}
    for ($i = 0; $i -lt $count; $i++) {
        $id = [int]$Reader.ReadUInt32()
        $children[$id] = $Reader.ReadUInt32() -band 0x7fffffff
    }
    return $children
}

function Get-IconData([IO.BinaryReader]$Reader, [long]$Root, [long]$Rva, [long]$Entry) {
    $languages = Get-ResourceChildren $Reader ($Root + $Entry)
    $data = $languages.Values | Select-Object -First 1
    if ($null -eq $data) { throw 'Empty icon resource' }
    $Reader.BaseStream.Position = $Root + $data
    $start = $Root + $Reader.ReadUInt32() - $Rva
    $size = $Reader.ReadUInt32()
    if ($size -gt 1MB -or $start -lt $Root -or $start + $size -gt $Reader.BaseStream.Length) { throw 'Invalid icon resource' }
    $Reader.BaseStream.Position = $start
    return ,$Reader.ReadBytes($size)
}

function Assert-Icon([IO.BinaryReader]$Reader, [long]$Root, [long]$Rva) {
    $types = Get-ResourceChildren $Reader $Root
    if (!$types[14] -or !$types[3]) { throw 'Missing icon resources' }
    $groups = Get-ResourceChildren $Reader ($Root + $types[14])
    $icons = Get-ResourceChildren $Reader ($Root + $types[3])
    foreach ($entry in $groups.Values) {
        $group = Get-IconData $Reader $Root $Rva $entry
        $count = [BitConverter]::ToUInt16($group, 4)
        for ($i = 0; $i -lt $count; $i++) {
            $at = 6 + 14 * $i
            if ($group[$at] -ne 32 -or $group[$at + 1] -ne 32) { continue }
            $id = [int][BitConverter]::ToUInt16($group, $at + 12)
            if (!$icons[$id]) { continue }
            $image = Get-IconData $Reader $Root $Rva $icons[$id]
            # PNG IHDR is big-endian. A bitmap includes both the image and its mask.
            if ([BitConverter]::ToString($image, 0, 8) -eq '89-50-4E-47-0D-0A-1A-0A') {
                if ([BitConverter]::ToString($image, 16, 8) -eq '00-00-00-20-00-00-00-20') { return }
            } elseif ([BitConverter]::ToInt32($image, 4) -eq 32 -and [BitConverter]::ToInt32($image, 8) -eq 64) { return }
        }
    }
    throw 'Missing 32x32 application icon'
}

function Assert-Binary([string]$Path, [bool]$Dll) {
    $reader = [IO.BinaryReader]::new([IO.File]::OpenRead($Path))
    try {
        if ($reader.ReadUInt16() -ne 0x5a4d) { throw 'Missing DOS signature' }
        $reader.BaseStream.Position = 60
        $pe = $reader.ReadUInt32()
        $reader.BaseStream.Position = $pe
        if ($reader.ReadUInt32() -ne 0x4550 -or $reader.ReadUInt16() -ne 0x8664) { throw 'Expected an x64 PE' }
        $sections = $reader.ReadUInt16()
        $reader.BaseStream.Position = $pe + 20
        $headerSize = $reader.ReadUInt16()
        $isDll = ($reader.ReadUInt16() -band 0x2000) -ne 0
        if ($isDll -ne $Dll -or $reader.ReadUInt16() -ne 0x20b) { throw 'Wrong PE image type' }
        if ($Dll) { return }
        $optional = $pe + 24
        $reader.BaseStream.Position = $optional + 68
        if ($reader.ReadUInt16() -ne 2) { throw 'Expected Windows GUI subsystem' }
        $reader.BaseStream.Position = $optional + 128
        $rva = $reader.ReadUInt32()
        for ($i = 0; $i -lt $sections; $i++) {
            $reader.BaseStream.Position = $optional + $headerSize + 40 * $i + 12
            $address = $reader.ReadUInt32()
            $size = $reader.ReadUInt32()
            $offset = $reader.ReadUInt32()
            if ($rva -ge $address -and $rva -lt $address + $size) {
                Assert-Icon $reader ($offset + $rva - $address) $rva
                return
            }
        }
        throw 'Missing PE resource directory'
    } finally { $reader.Dispose() }
}

function Assert-PrivateDataAbsent([string]$Path, [regex]$Pattern) {
    # Overlap chunk boundaries, and check both alignments of embedded UTF-16 strings.
    $stream = [IO.File]::OpenRead($Path)
    try {
        $buffer = [byte[]]::new(1MB)
        while ($stream.Position -lt $stream.Length) {
            $n = $stream.Read($buffer, 0, $buffer.Length)
            if ($n -eq 0) { throw 'Short read scanning share' }
            if ($Pattern.IsMatch([Text.Encoding]::UTF8.GetString($buffer, 0, $n))) { throw 'Personal data in share (UTF-8)' }
            foreach ($encoding in @([Text.Encoding]::Unicode, [Text.Encoding]::BigEndianUnicode)) {
                foreach ($start in 0, 1) {
                    if ($Pattern.IsMatch($encoding.GetString($buffer, $start, $n - $start))) { throw 'Personal data in share (UTF-16)' }
                }
            }
            if ($stream.Position -lt $stream.Length) { $stream.Position -= [Math]::Min(1024, $n - 1) }
        }
    } finally { $stream.Dispose() }
}

$repo = (Get-Item -LiteralPath $RepoDir).FullName
$out = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutDir)
if (Test-Path -LiteralPath $out) { throw 'OutDir must be new' }
$out = $out.TrimEnd([char[]]'\/')
if ($ZipPath) {
    $zip = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ZipPath)
    if ($zip -eq $out -or [IO.Path]::GetExtension($zip) -ne '.zip' -or (Test-Path -LiteralPath $zip)) { throw 'ZipPath must be a new .zip file' }
    if (!(Test-Path -LiteralPath ([IO.Path]::GetDirectoryName($zip)) -PathType Container)) { throw 'ZipPath needs an existing parent outside OutDir' }
}

$allowed = @{
    'PlayCaddy.exe' = $StageExe
    'WebView2Loader.dll' = $WebView2Dll
}
$plugins = @(git -C $repo ls-files -- plugins)
if ($LASTEXITCODE -ne 0) { throw 'Cannot list tracked plugins' }
$runtime = @($plugins | Where-Object { $_ -cmatch '^plugins/[a-z0-9-]+/(plugin\.toml|LICENSE|README\.md|src/[a-z0-9_-]+\.(lua|py))$' })
if (!($runtime -match '/plugin\.toml$')) { throw 'Missing plugin manifests' }
foreach ($path in @('LICENSE', 'ui/locales/es_ES.toml', 'ui/locales/en_US.toml') + $runtime) {
    $source = Join-Path $repo $path
    $parent = [IO.Directory]::GetParent($source)
    while ($parent -and $parent.FullName -ne $repo) {
        if ($parent.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Redirected package directory' }
        $parent = $parent.Parent
    }
    $allowed.Add($path, $source)
}

$patterns = @('[a-z]:[\\/]+users[\\/]+', '/(?-i:home|Users)/[^/\s]+')
if ($env:USERPROFILE) { $patterns += [regex]::Escape($env:USERPROFILE) }
foreach ($user in @([Environment]::UserName, $env:USERNAME, [IO.Path]::GetFileName($env:USERPROFILE))) {
    if ($user) { $patterns += '(?<![\w])' + [regex]::Escape($user) + '(?![\w])' }
}
$privateData = [regex]::new(($patterns -join '|'), [Text.RegularExpressions.RegexOptions]::IgnoreCase)
$stage = Join-Path ([IO.Path]::GetDirectoryName($out)) ([IO.Path]::GetRandomFileName())
$null = New-Item -ItemType Directory -Path $stage
try {
    foreach ($path in $allowed.Keys) {
        if ($privateData.IsMatch($path)) { throw 'Personal data in share filename' }
        $file = Get-Item -LiteralPath $allowed[$path] -Force
        if ($file -isnot [IO.FileInfo] -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Invalid share source' }
        $target = Join-Path $stage $path
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
        # Only the unnamed data stream, never alternate streams or hidden attributes.
        $source = $file.OpenRead()
        try {
            $dest = [IO.File]::Open($target, [IO.FileMode]::CreateNew)
            try { $source.CopyTo($dest) } finally { $dest.Dispose() }
        } finally { $source.Dispose() }
        Assert-PrivateDataAbsent $target $privateData
    }
    $app = Join-Path $stage 'PlayCaddy.exe'
    Assert-Binary $app $false
    Assert-Binary (Join-Path $stage 'WebView2Loader.dll') $true
    $files = @(Get-ChildItem -LiteralPath $stage -Recurse -Force -File)
    if ($files.Count -ne $allowed.Count) { throw 'Unexpected share inventory' }
    foreach ($file in $files) {
        $name = $file.FullName.Substring($stage.Length + 1).Replace('\', '/')
        if (!$allowed.ContainsKey($name) -or $name -match '(^|/)(themes|tests|__pycache__)/|\.(sqlite|dpapi|log|pdb|pyc|blood)$') { throw 'Forbidden share file' }
    }
    $size = ($files | Measure-Object Length -Sum).Sum
    $hash = (Get-FileHash -LiteralPath $app -Algorithm SHA256).Hash
    if ($ZipPath) {
        $items = (Get-ChildItem -LiteralPath $stage -Force).FullName
        $tempZip = "$stage.zip"
        try {
            Compress-Archive -LiteralPath $items -DestinationPath $tempZip
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $archive = [IO.Compression.ZipFile]::OpenRead($tempZip)
            try {
                $missing = $allowed.Clone()
                foreach ($entry in $archive.Entries) {
                    $name = $entry.FullName.Replace('\', '/')
                    if (!$missing.ContainsKey($name)) { throw 'Unexpected zip entry' }
                    $missing.Remove($name)
                }
                if ($missing.Count) { throw 'Incomplete zip' }
            } finally { $archive.Dispose() }
            $zipHash = (Get-FileHash -LiteralPath $tempZip -Algorithm SHA256).Hash
            [IO.File]::Move($tempZip, $zip)
        } finally {
            if (Test-Path -LiteralPath $tempZip) { Remove-Item -LiteralPath $tempZip -Force }
        }
    }
    [IO.Directory]::Move($stage, $out)
    if ($ZipPath) { Write-Output "Zip SHA-256: $zipHash" }
    Write-Output "Share: $($files.Count) files, $size bytes; PlayCaddy SHA-256: $hash"
} finally {
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
}

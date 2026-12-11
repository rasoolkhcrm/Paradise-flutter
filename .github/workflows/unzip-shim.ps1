# Minimal `unzip` replacement backed by .NET's System.IO.Compression.
# Used by the Windows jobs in .github/workflows (ci.yml and release.yml)
# because subosito/flutter-action's setup.sh extracts the Flutter SDK
# with the `unzip` command under Git Bash, but windows-latest runners
# no longer ship unzip.exe on PATH.
#
# The workflow itself never extracts any archive — the only consumer
# of `unzip` is flutter-action's SDK extraction — so this shim only
# needs to cover the flags setup.sh uses: -q, -o, and -d <dir>.
# It is NOT a general-purpose unzip: it ignores unknown flags and
# extracts the whole archive into a fresh directory (existing files
# are never overwritten).
#
# Why not Expand-Archive: on windows-latest the bundled
# Microsoft.PowerShell.Archive module calls the 3-argument
# [ZipFileExtensions]::ExtractToDirectory overload, which does not
# exist on the .NET runtime under the runner's PowerShell 7
# ("Cannot find an overload for ExtractToDirectory and the argument
# count: 3", seen on windows-latest 2026-12-11, with and without
# -Force). So this shim extracts entries directly with
# ZipArchiveEntry.ExtractToFile, which exists on every .NET runtime.
#
# Usage (via the companion unzip-shim.cmd, which must sit next to
# this file and be on PATH as `unzip`):
#   unzip [-q] [-o] <archive.zip> [-d <destdir>]

$archive = $null
$dest = '.'
$i = 0
while ($i -lt $args.Count) {
    $a = $args[$i]
    if ($a -eq '-d') {
        $i++
        if ($i -ge $args.Count) { Write-Error 'unzip shim: -d needs a directory'; exit 1 }
        $dest = $args[$i]
    } elseif ($a -like '-d*') {
        $dest = $a.Substring(2)
    } elseif ($a -like '-*') {
        # Ignore flags such as -q, -o, or combined forms like -qo.
    } else {
        $archive = $a
    }
    $i++
}
if (-not $archive) { Write-Error 'unzip shim: no archive given'; exit 1 }
if (-not (Test-Path -LiteralPath $archive)) { Write-Error "unzip shim: archive not found: $archive"; exit 1 }

Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [System.IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $archive).Path)
try {
    foreach ($entry in $zip.Entries) {
        $name = $entry.FullName.Replace('/', [System.IO.Path]::DirectorySeparatorChar)
        # Zip-slip guard: never write outside the destination.
        if ($name -like '*..*') { Write-Error "unzip shim: unsafe entry: $($entry.FullName)"; exit 1 }
        $target = Join-Path $dest $name
        if ($entry.Name -eq '') {
            New-Item -ItemType Directory -Force -Path $target | Out-Null
        } else {
            $parent = Split-Path $target -Parent
            if ($parent) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
            [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $target)
        }
    }
} finally {
    $zip.Dispose()
}

# Minimal `unzip` replacement backed by PowerShell's built-in
# Expand-Archive. Used by the Windows jobs in .github/workflows
# (ci.yml and release.yml) because subosito/flutter-action's setup.sh
# extracts the Flutter SDK with the `unzip` command under Git Bash,
# but windows-latest runners no longer ship unzip.exe on PATH.
#
# The workflow itself never extracts any archive — the only consumer
# of `unzip` is flutter-action's SDK extraction — so this shim only
# needs to cover the flags setup.sh uses: -q, -o, and -d <dir>.
# It is NOT a general-purpose unzip: it ignores unknown flags,
# extracts the whole archive, and never overwrites existing files:
# Expand-Archive -Force calls the 3-argument
# [ZipFileExtensions]::ExtractToDirectory overload, which does not
# exist on the .NET runtime under the runner's PowerShell 7
# ("Cannot find an overload for ExtractToDirectory and the argument
# count: 3", seen on windows-latest 2026-12-11). The only consumer
# (flutter-action's SDK extraction) always extracts into a fresh
# directory, so overwrite is never needed.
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
# No -Force here: see the header comment. The destination is always
# fresh for the SDK extraction this shim exists for.
Expand-Archive -LiteralPath $archive -DestinationPath $dest

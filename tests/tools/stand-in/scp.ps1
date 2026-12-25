#requires -Version 5.1
$ErrorActionPreference = 'Stop'

function Get-PlainPath($path) {
    if ($path -notmatch '^[^@\\/]+@([^:]+):(.+)$') { return $path }
    return $Matches[2].Replace('C:/work/', "$env:UNISON_WORLD\pcs\$($Matches[1])\work\").Replace('/', '\')
}

$from = Get-PlainPath ([string]$args[$args.Count - 2])
$to = Get-PlainPath ([string]$args[$args.Count - 1])
if (-not (Test-Path $from)) { Write-Host "no such file: $from"; exit 1 }
Copy-Item $from $to -Recurse -Force
if ($to -match '(.+\\pcs\\[^\\]+)\\work\\.+\.ps1$') { [IO.File]::WriteAllText($to, [IO.File]::ReadAllText($to).Replace('C:\work\', "$($Matches[1])\work\")) }
exit 0

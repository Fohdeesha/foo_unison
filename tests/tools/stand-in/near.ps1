#requires -Version 5.1
$env:PATH = "$PSScriptRoot;$env:PATH"
foreach ($name in 'ssh', 'scp') {
    if ((Get-Command $name).Source -ne "$PSScriptRoot\$name.ps1") { Write-Host "$name is not the stand-in"; exit 99 }
}
$clockOffset = if ($env:UNISON_NOW) { [datetime]$env:UNISON_NOW - [datetime]::Now } else { [timespan]::Zero }

function Get-Date {
    param([string]$Format)
    $now = [datetime]::Now + $clockOffset
    if ($Format) { return $now.ToString($Format) }
    return $now
}

function Start-Sleep {
    param([int]$Seconds, [int]$Milliseconds)
    Microsoft.PowerShell.Utility\Start-Sleep -Milliseconds 20
    if (Test-Path "$env:UNISON_WORLD\on-sleep.ps1") { & "$env:UNISON_WORLD\on-sleep.ps1" $Seconds }
}

function Wait-Job {
    param([Parameter(Position = 0)]$Job, [int]$Timeout)
    Microsoft.PowerShell.Core\Wait-Job $Job -Timeout 1
}

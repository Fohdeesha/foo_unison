#requires -Version 5.1
$ErrorActionPreference = 'Continue'
$alive = Join-Path $PSScriptRoot 'alive.txt'
$log = Join-Path $PSScriptRoot 'guard.log'
$service = 'HKLM:\SYSTEM\CurrentControlSet\Services\mpssvc'
$limitMinutes = 15

function Write-Log($text) {
    Add-Content -Path $log -Value ("{0} {1}" -f (Get-Date -Format s), $text)
}

for (;;) {
    Start-Sleep -Seconds 60
    if (-not (Test-Path (Join-Path $PSScriptRoot 'state.json'))) { exit 0 }
    $age = 999
    if (Test-Path $alive) { $age = ((Get-Date) - (Get-Item $alive).LastWriteTime).TotalMinutes }
    if ($age -lt $limitMinutes) { continue }
    Write-Log ("no contact for {0:N0} minutes: putting the firewall back as it was saved" -f $age)
    $start = (Get-ItemProperty $service).Start
    try {
        & (Join-Path $PSScriptRoot 'firewall-remote.ps1') -Action restore | ForEach-Object { Write-Log $_ }
    } catch {
        Write-Log "putting it back failed: $($_.Exception.Message)"
    }
    if ((Get-ItemProperty $service).Start -ne $start) {
        Write-Log 'restarting to bring the firewall service back'
        Restart-Computer -Force
    } else {
        Set-Content -Path $alive -Value (Get-Date -Format s)
    }
}

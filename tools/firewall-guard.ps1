#requires -Version 5.1
$ErrorActionPreference = 'Continue'
$folder = 'C:\work\foo_unison-fw'
$alive = Join-Path $folder 'alive.txt'
$log = Join-Path $folder 'guard.log'
$limitMinutes = 15

for (;;) {
    Start-Sleep -Seconds 60
    if (-not (Test-Path (Join-Path $folder 'firewall-guard.ps1'))) { exit 0 }
    $age = 999
    if (Test-Path $alive) { $age = ((Get-Date) - (Get-Item $alive).LastWriteTime).TotalMinutes }
    if ($age -lt $limitMinutes) { continue }
    Add-Content -Path $log -Value ("{0} no contact for {1:N0} minutes: putting the firewall services back" -f (Get-Date -Format s), $age)
    $mps = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\mpssvc').Start
    Set-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\BFE' -Name Start -Value 2
    Set-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\mpssvc' -Name Start -Value 2
    Start-Service BFE -ErrorAction SilentlyContinue
    if ($mps -eq 2) {
        Start-Service mpssvc -ErrorAction SilentlyContinue
        Set-NetFirewallProfile -All -Enabled False -NotifyOnListen False -ErrorAction SilentlyContinue
    }
    Set-Content -Path $alive -Value (Get-Date -Format s)
    if ($mps -ne 2) {
        Add-Content -Path $log -Value ("{0} restarting to bring the firewall service back" -f (Get-Date -Format s))
        Restart-Computer -Force
    }
}

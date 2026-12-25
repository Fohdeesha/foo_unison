#requires -Version 5.1
param(
    [string]$Task = 'm0',
    [string]$MainHost = '192.168.1.93',
    [string]$FollowerHost = '192.168.1.90',
    [string]$Key = (Join-Path $env:USERPROFILE '.ssh\egm-vm-testing.key'),
    [string]$LockFolder = 'C:\work\LOCKS',
    [int]$WaitMinutes = 60,
    [int]$YieldSeconds = 90,
    [int]$TimeoutSeconds = 1200,
    [ValidateSet('', 'blocked', 'allowed')][string]$Firewall = '',
    [switch]$Reverse
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

if ($Reverse -and $Firewall) { throw 'the second PC runs with its firewall off and it is not changed: -Firewall goes only with the VM as the leader' }
Import-Module (Join-Path $PSScriptRoot 'common.psm1') -Force

$root = Split-Path -Parent $PSScriptRoot
$who = "foo_unison-$Task"
$near = "C:\work\$who"
$nearUnix = "C:/work/$who"
$far = 'C:\work\foo_unison-lan'
$farUnix = 'C:/work/foo_unison-lan'
$variant = if ($Reverse) { 'reverse' } elseif ($Firewall) { "firewall-$Firewall" } else { 'plain' }
$results = Join-Path $root "build\vm\lan-$variant"
$main = "jon@$MainHost"
$follower = "jon@$FollowerHost"
$busyPrograms = @('foobar2000', 'Arena', 'Avenue', 'Resolume', 'RobotStudio', 'Liberation')
$show = 'FAIL|RESULT|TIMEOUT|note:|finished|leftover'
$failed = $false
$made = $false
$armed = $false
Initialize-Tools $who $Key $LockFolder $YieldSeconds

try {
    $busy = @(Get-RunningPrograms $follower $busyPrograms)
    if ($busy.Count -gt 0) { throw "the second PC is in use ($($busy -join ', ') running); nothing was started there" }
    Write-Step "the second PC runs none of: $($busyPrograms -join ', ')"
    $built = (Get-Remote $main "(Test-Path $near\build\bin\x64\unison_client.exe) -and (Test-Path $near\build\bin\Win32\foo_unison.dll) -and (Test-Path $near\cache\foobar2000_v1.6.20.exe)") -join ''
    if ($built.Trim() -ne 'True') { throw "no build in $near on the leader; run tools\vm.ps1 -Build and a scenario first" }

    Enter-Locks @('win-build', 'win-desktop') 'two-machine test, leader side' $WaitMinutes

    Write-Step 'preparing both PCs'
    New-RemoteFolder $follower $far @('tests\rigs', 'tools', 'build\bin\Win32', 'build\bin\x64', 'cache')
    $made = $true
    $vmScript = if ($Reverse) { 'lan-follower.ps1' } else { 'lan-main.ps1' }
    $robotScript = if ($Reverse) { 'lan-main.ps1' } else { 'lan-follower.ps1' }
    foreach ($file in 'Rig.psm1', $vmScript) { Send-File $main (Join-Path $root "tests\rigs\$file") "$nearUnix/tests/rigs/$file" }
    foreach ($file in 'tools\firewall-remote.ps1', 'tools\firewall-guard.ps1', 'tools\desktop-task.ps1') { Send-File $main (Join-Path $root $file) "$nearUnix/$($file.Replace('\', '/'))" }
    foreach ($file in 'Rig.psm1', $robotScript) { Send-File $follower (Join-Path $root "tests\rigs\$file") "$farUnix/tests/rigs/$file" }
    Send-File $follower (Join-Path $root 'tools\desktop-task.ps1') "$farUnix/tools/desktop-task.ps1"
    foreach ($file in 'build/bin/Win32/foo_unison.dll', 'build/bin/Win32/foo_unison_testdriver.dll', 'build/bin/x64/foo_unison.dll', 'build/bin/x64/foo_unison_testdriver.dll', 'build/bin/x64/unison_client.exe', 'cache/foobar2000_v1.6.20.exe', 'cache/foobar2000-x64_v2.26.3.exe') {
        Copy-Remote $main "$nearUnix/$file" $follower "$farUnix/$file"
    }
    $same = (Get-Remote $follower "(Get-FileHash $far\build\bin\x64\foo_unison.dll).Hash") -join ''
    $source = (Get-Remote $main "(Get-FileHash $near\build\bin\x64\foo_unison.dll).Hash") -join ''
    if ($same.Trim() -ne $source.Trim()) { throw 'the component on the second PC is not the one that was built' }

    if (Test-Path $results) { Remove-Item $results -Recurse -Force }
    New-Item -ItemType Directory -Force $results | Out-Null
    if ($Firewall) {
        Save-Firewall $main $near $results
        $armed = $true
        Write-Step "Windows Firewall on the VM: on, notices on$(if ($Firewall -eq 'allowed') { ', foobar2000 of the leader allowed' } else { ', no rule for foobar2000' })"
        [void](Invoke-Firewall $main $near 'on')
        if ($Firewall -eq 'allowed') { [void](Invoke-Firewall $main $near 'allow' "$near\rigs\lan-main-1.6.20\foobar2000.exe") }
    }
    $sayAlive = { if ($armed) { [void](Invoke-Firewall $main $near 'alive') } }

    $blocked = if ($Firewall -eq 'blocked') { ' -Blocked' } else { '' }
    if ($Reverse) {
        $mainTarget = $follower; $mainRoot = $far; $mainUnix = $farUnix; $mainIp = $FollowerHost
        $followerTarget = $main; $followerRoot = $near; $followerUnix = $nearUnix
    } else {
        $mainTarget = $main; $mainRoot = $near; $mainUnix = $nearUnix; $mainIp = $MainHost
        $followerTarget = $follower; $followerRoot = $far; $followerUnix = $farUnix
    }
    $mainCommand = "powershell -NoProfile -ExecutionPolicy Bypass -File $mainRoot\tools\desktop-task.ps1 -Name foo_unison-lan-main -Script $mainRoot\tests\rigs\lan-main.ps1 -Out $mainRoot\results\lan-main -TimeoutSeconds $TimeoutSeconds"
    if ($blocked) { $mainCommand += " -ScriptArguments '$blocked'" }
    $followerCommand = "powershell -NoProfile -ExecutionPolicy Bypass -File $followerRoot\tools\desktop-task.ps1 -Name foo_unison-lan -Script $followerRoot\tests\rigs\lan-follower.ps1 -Out $followerRoot\results\lan-follower -TimeoutSeconds $TimeoutSeconds -ScriptArguments '-MainAddress $mainIp$blocked'"
    Write-Step "starting the leader on $(if ($Reverse) { 'the second PC' } else { 'the VM' })"
    $mainJob = Start-Remote $mainTarget $mainCommand
    Start-Sleep -Seconds 45
    Write-Step "starting two followers on $(if ($Reverse) { 'the VM' } else { 'the second PC' })"
    $code = Wait-Remote (Start-Remote $followerTarget $followerCommand) ($TimeoutSeconds + 180) $show $sayAlive
    if ($code -ne 0) { $failed = $true; Write-Step "the follower side failed ($code)" }
    Write-Step 'waiting for the leader side'
    $code = Wait-Remote $mainJob ($TimeoutSeconds + 180) $show $sayAlive
    if ($code -ne 0) { $failed = $true; Write-Step "the leader side failed ($code)" }

    [void](Receive-File $mainTarget "$mainUnix/results/lan-main" $results)
    [void](Receive-File $followerTarget "$followerUnix/results/lan-follower" $results)
    Write-Step "results in $results"
} catch {
    $failed = $true
    Write-Host "FAILED: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace
} finally {
    if ($armed) {
        try {
            Restore-Firewall $main $near $results
        } catch {
            $failed = $true
            Write-Host "RESTORING THE VM FIREWALL FAILED: $($_.Exception.Message)"
        }
    }
    if ($made) {
        try {
            Remove-RemoteFolder $follower $far @('foo_unison-lan-main', 'foo_unison-lan')
        } catch {
            $failed = $true
            Write-Host "CLEANUP OF THE SECOND PC FAILED: $($_.Exception.Message)"
        }
    }
    Exit-Locks
}
if ($failed) { exit 1 }
exit 0

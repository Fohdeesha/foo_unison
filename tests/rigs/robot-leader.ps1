#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [Parameter(Mandatory = $true)][string]$Package,
    [Parameter(Mandatory = $true)][string]$Driver,
    [Parameter(Mandatory = $true)][string]$Version,
    [string]$Install = 'C:\Program Files (x86)\foobar2000',
    [int]$Port = 47816,
    [int]$Followers = 3,
    [string]$FollowerAddress = '192.168.1.93'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out -PortName 'robot' -Peers @($FollowerAddress)

function Write-Lists([string]$file, $lists) {
    [IO.File]::WriteAllText((Join-Path $Out $file), (@($lists | ForEach-Object { $_.Name + "`n" + ($_.Entries -join "`n") }) -join "`n--`n"), (New-Object Text.UTF8Encoding $false))
}

$rig = New-InstalledRig 'robot-production' $Install

try {
    Assert-Rig (Test-Path $rig.Exe) "the installed foobar2000 is at $($rig.Exe)"
    if (Get-Process foobar2000 -ErrorAction SilentlyContinue) { throw 'foobar2000 is running, so nothing is installed' }
    $driverFolder = Join-Path $rig.Profile 'user-components\foo_unison_testdriver'
    New-Item -ItemType Directory -Force $driverFolder | Out-Null
    Copy-Item $Driver (Join-Path $driverFolder 'foo_unison_testdriver.dll') -Force

    Write-Rig '---- installing the package through foobar2000''s own component installer'
    $first = Start-Process $rig.Exe -ArgumentList '/addcomponent', "`"$Package`"" -WorkingDirectory $rig.Dir -PassThru
    $firstId = $first.Id
    $installer = Wait-RigUntil { @(Get-Process foobar2000 -ErrorAction SilentlyContinue).Count -gt 0 -and [RigWindows]::FindAnyWindow($titleInstaller) -ne [IntPtr]::Zero } 40
    Assert-Rig $installer 'foobar2000 asked whether to install the component'
    Save-RigScreenshot (Join-Path $Out 'leader-1-installer.png')
    Assert-Rig ([RigWindows]::ClickAnyButton($titleInstaller, 'Yes')) 'answered Yes'
    $applied = Wait-RigUntil { [RigWindows]::ClickAnyButton($titleComponents, 'Apply') } 20
    Assert-Rig $applied 'the Components page offered Apply, pressed'
    Start-Sleep -Seconds 1
    Save-RigScreenshot (Join-Path $Out 'leader-2-applied.png')
    foreach ($title in @('Restart', 'foobar2000')) {
        if ([RigWindows]::ClickAnyButton($title, 'OK') -or [RigWindows]::ClickAnyButton($title, 'Yes')) { Note "restart prompt '$title' confirmed" }
    }
    $restarted = Wait-RigRestarted $rig $firstId 60
    Assert-Rig $restarted "foobar2000 restarted with the component and the test driver (first process $firstId)"
    if (-not $restarted) { throw 'foobar2000 did not come back after installing the component' }
    Start-Sleep -Seconds 1
    $components = Invoke-Driver $rig 'components'
    $mine = @($components | Where-Object { $_ -like "foo_unison`t*" })
    Note "component: $($mine -join ' ' -replace "`t", ' ')"
    Assert-Rig ($mine.Count -eq 1 -and $mine[0] -ceq "foo_unison`tUnison`t$Version") "foobar2000 lists Unison $Version"
    foreach ($line in (Invoke-Driver $rig 'info')) { Note "info: $($line -replace "`t", ' ')" }

    $before = Get-Lists $rig
    $entryCount = 0
    foreach ($list in $before) { $entryCount += $list.Count }
    Note "this foobar2000 holds $($before.Count) playlists with $entryCount entries"
    Write-Lists 'leader-before.txt' $before
    [IO.File]::WriteAllLines((Join-Path $Out 'leader-names.txt'), [string[]]@($before | ForEach-Object { $_.Name }), (New-Object Text.UTF8Encoding $false))

    Write-Rig '---- Leader'
    [void](Invoke-Driver $rig 'stall' @('start'))
    Set-Leader $rig $Port 'Robot leader'
    Assert-Rig (Open-UnisonPage $rig) 'the page opens for the followers'
    Save-RigScreenshot (Join-Path $Out 'leader-3-page.png')
    $joined = Wait-RigUntil { (Get-Status $rig) -like ($say.Followers -f $Followers) } 240
    Note "page: $(Get-Status $rig)"
    Assert-Rig $joined "$Followers followers connected"
    Start-Sleep -Seconds 20
    $first = (Invoke-Driver $rig 'stall' @('read'))[0] -replace "`t", ' '
    Note "longest pause of the main thread from Apply through the followers' first syncs: $first"
    Assert-Rig (Close-UnisonPage $rig) 'the page closes'
    [void](Invoke-Driver $rig 'stall' @('start'))
    Start-Sleep -Seconds 40

    Write-Rig '---- a test playlist made, changed, renamed and deleted here'
    $index = Add-Playlist $rig 'Unison test' @(1..3 | ForEach-Object { 'file://D:\Music\Unison test\{0:D2}.flac' -f $_ })
    Note 'made Unison test with 3 tracks'
    Start-Sleep -Seconds 30
    Add-Items $rig $index @('file://D:\Music\Unison test\04.flac')
    Note 'appended track 04'
    Start-Sleep -Seconds 30
    [void](Invoke-Driver $rig 'rename' @("$index", 'Unison test renamed'))
    Note 'renamed it'
    Start-Sleep -Seconds 30
    [void](Invoke-Driver $rig 'remove' @("$index"))
    Note 'deleted it'
    Start-Sleep -Seconds 40

    $stall = (Invoke-Driver $rig 'stall' @('stop'))[0] -replace "`t", ' '
    Note "longest pause of the main thread while the test playlist was made, changed, renamed and deleted: $stall"
    $after = Get-Lists $rig
    $difference = Compare-RigLists $before $after -InOrder
    Assert-Rig ($difference -eq '') "every playlist of this foobar2000 is exactly as before (names, order, entries)$(Show-Difference $difference)"
    if ($difference) { Write-Lists 'leader-after.txt' $after }
    foreach ($line in (Get-ConsoleLines $rig '*Unison*')) { Note "console: $line" }

    Set-RoleOff $rig
    $stopped = Stop-Rig $rig
    Assert-Rig $stopped.Clean "foobar2000 closes cleanly ($($stopped.Milliseconds) ms)"
} catch {
    Assert-Rig $false "robot leader stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'leader-stopped.png')
} finally {
    Complete-RigRun $Out
}

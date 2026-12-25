#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [Parameter(Mandatory = $true)][string]$LeaderAddress,
    [Parameter(Mandatory = $true)][string]$ClashFile,
    [string]$Install = 'C:\Program Files (x86)\foobar2000'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
$leaderHost, $leaderPort = $LeaderAddress -split ':'
Start-RigRun $Out -PortName 'robot' -Peers @($leaderHost)

$ClashName = ([IO.File]::ReadAllLines($ClashFile, [Text.Encoding]::UTF8))[0]

function Get-BackupFolders([string]$why) {
    return ,@((Get-BackupNames $rig "* $why*") | Where-Object { $_ -notlike '*.writing' })
}

$rig = New-InstalledRig 'robot-production' $Install

try {
    if (Get-Process foobar2000 -ErrorAction SilentlyContinue) { throw 'foobar2000 is running, so the test does not start it' }
    Assert-Rig ((Start-Rig $rig) -ge 0) 'the installed foobar2000 started with the component'
    $before = Get-Lists $rig
    $own = @($before | Where-Object { -not $_.Mirror })
    Note "this foobar2000 holds $($before.Count) playlists, $(@($before | Where-Object { $_.Mirror }).Count) of them tagged as mirrors"
    Assert-Rig (@($own | Where-Object { $_.Name -ceq $ClashName }).Count -ge 1) "a playlist of its own is named '$ClashName'"
    $existingFollowing = (Get-BackupFolders $reason.Following).Count

    Write-Rig '---- Follower of the leader on the build VM'
    Assert-Rig (Open-UnisonPage $rig) 'the Unison page opens'
    [void](Invoke-Driver $rig 'stall' @('start'))
    $done = Set-PageChoice $rig $idRole $roleFollower
    Add-KnownLeader $leaderPort 'Robot test leader'
    $label = Select-RigLeader $rig 'Robot test leader' 15
    Note "the search found the leader of this test: $label"
    Assert-Rig ($done -and (Push-RigApply $rig)) 'Follower applied'
    Assert-Follows $rig $LeaderAddress 60
    $synced = Wait-RigUntil {
        $a = Get-List $rig 'Unison A' 'mirror'; $b = Get-List $rig 'Unison B' 'mirror'; $c = Get-List $rig 'Unison C' 'mirror'
        $a -and $b -and $c -and $a.Count -eq 10 -and $b.Count -eq 5 -and $c.Count -eq 3
    } 120
    Assert-Rig $synced 'the three playlists of the leader arrived with their tracks'
    Assert-Rig (Wait-Status $rig ($say.Waiting -f 1) 30) "the same-named playlist waits for a decision: '$(Get-Status $rig)'"
    Save-RigScreenshot (Join-Path $Out 'follower-1-page.png')
    Assert-Rig (Close-UnisonPage $rig) 'the page closes'
    $following = Get-BackupFolders $reason.Following
    Assert-Rig ($following.Count -eq $existingFollowing + 1) 'one new "before following" backup'
    if ($following.Count -gt 0) {
        $newest = $following | Sort-Object | Select-Object -Last 1
        $files = @(Get-ChildItem (Join-Path $rig.Profile "unison-backups\$newest") -Filter '*.fpl').Count
        Note "backup ${newest}: $files files"
        Assert-Rig ($files -eq $before.Count) "the backup holds every playlist ($files of $($before.Count))"
    }
    $difference = Compare-RigLists $own @((Get-Lists $rig) | Where-Object { -not $_.Mirror }) -InOrder
    Assert-Rig ($difference -eq '') "every playlist of its own is exactly as before, the same-named one included$(Show-Difference $difference)"

    Write-Rig '---- a track removed from a mirror here'
    $a = Get-List $rig 'Unison A' 'mirror'
    $removed = $a.Entries[1]
    [void](Invoke-Driver $rig 'removeitems' @("$($a.Index)", '1', '1'))
    Start-Sleep -Seconds 5
    $copies = @((Get-Lists $rig) | Where-Object { $_.Name -like 'Unison A (local*' })
    Assert-Rig ($copies.Count -eq 0) 'the removal is kept in the mirror without a local copy'
    Assert-Rig (Wait-RigUntil { $m = Get-List $rig 'Unison A' 'mirror'; $m -and $m.Count -eq 10 -and -not $m.Entries.Contains($removed) } 180) 'the leader''s added track arrived and the removed track stays out'
    Assert-Rig (Wait-RigUntil { -not (Get-List $rig 'Unison B' 'mirror') } 180) 'the mirror the leader deleted is gone'
    Assert-Rig (Wait-RigUntil { (Get-BackupFolders $reason.Deleting).Count -ge 1 } 30) 'it was saved to a backup before it went'

    $first = (Invoke-Driver $rig 'stall' @('read'))[0] -replace "`t", ' '
    Note "longest pause of the main thread from Apply through the first sync, the backups, the kept removal and the deleted mirror: $first"

    Write-Rig '---- closed and started again'
    $stopped = Stop-Rig $rig
    Assert-Rig $stopped.Clean "foobar2000 closes cleanly ($($stopped.Milliseconds) ms)"
    Assert-Rig ((Start-Rig $rig) -ge 0) 'started again'
    Assert-Rig (Open-UnisonPage $rig) 'the page opens'
    [void](Invoke-Driver $rig 'stall' @('start'))
    Assert-Rig (Wait-Status $rig $say.Connected 60) "connected again: '$(Get-Status $rig)'"
    Start-Sleep -Seconds 5
    $m = Get-List $rig 'Unison A' 'mirror'
    Assert-Rig ($m -and $m.Count -eq 10 -and -not $m.Entries.Contains($removed)) 'the kept removal survived the restart'
    Assert-Rig ((Get-BackupFolders $reason.Following).Count -eq $existingFollowing + 1) 'no second "before following" backup after the restart'
    $stall = (Invoke-Driver $rig 'stall' @('read'))[0] -replace "`t", ' '
    Note "longest pause of the main thread after the restart, while it connected again and checked every mirror: $stall"
    foreach ($line in (Get-ConsoleLines $rig '*Unison*')) { Note "console: $line" }
    Assert-Rig ((Set-PageChoice $rig $idRole $roleOff) -and (Push-RigApply $rig)) 'Off applied'
    Assert-Rig (Close-UnisonPage $rig) 'the page closes'
    $difference = Compare-RigLists $own @((Get-Lists $rig) | Where-Object { -not $_.Mirror }) -InOrder
    Assert-Rig ($difference -eq '') "its own playlists are still exactly as before$(Show-Difference $difference)"
    $stopped = Stop-Rig $rig
    Assert-Rig $stopped.Clean "foobar2000 closes cleanly ($($stopped.Milliseconds) ms)"
} catch {
    Assert-Rig $false "robot follower stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'follower-stopped.png')
} finally {
    Complete-RigRun $Out
}

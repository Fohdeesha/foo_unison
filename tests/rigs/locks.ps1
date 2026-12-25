#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$port = 48301

function Lock-List($rig, [string]$name, [string]$mask, [string]$kind) {
    $answer = (Invoke-Driver $rig 'probelock' @("$(Find-Index $rig $name $kind)", 'Refusing lock', $mask))[0]
    Assert-Rig ($answer -eq 'installed') "$($rig.Name): another component's lock that refuses '$mask' only, on '$name' ($answer)"
}

function Unlock-List($rig, [string]$name, [string]$kind) {
    $answer = Invoke-Driver $rig 'probeunlock' @("$(Find-Index $rig $name $kind)")
    Assert-Rig ((Get-Field $answer 'removed') -eq '1') "$($rig.Name): the lock on '$name' taken off ($($answer -join ', ' -replace "`t", ' '))"
    return [int](Get-Field $answer 'refusals')
}

function Assert-Refused($rig, [string]$verb, [string[]]$arguments, [string]$what) {
    $said = 'it went through'
    try { [void](Invoke-Driver $rig $verb $arguments) } catch { $said = $_.Exception.Message }
    Assert-Rig ($said -like '* refused*' -and $said -notlike '*did not answer*') "$($rig.Name): foobar2000 refuses $what ($said)"
}

try {
    $leader = New-Instance 'locks-leader-2.26.3-x64' '2.26.3-x64'
    $followers = @(
        (New-Instance 'locks-follower-1.6.20' '1.6.20'),
        (New-Instance 'locks-follower-2.26.3-x86' '2.26.3-x86'),
        (New-Instance 'locks-follower-2.26.3-x64' '2.26.3-x64')
    )
    $names = @('No removing', 'No adding', 'No renaming', 'No deleting', 'Free 1', 'Free 2')
    foreach ($name in $names) { [void](Add-Playlist $leader $name (Tracks $name (1..4))) }
    foreach ($follower in $followers) {
        [void](Add-Playlist $follower 'Mine' (Tracks 'Mine' 1, 2))
        $follower.Own = Get-Lists $follower
    }
    Set-Leader $leader $port
    foreach ($follower in $followers) {
        Set-Follower $follower $port
        foreach ($name in $names) { Assert-List $follower $name (Tracks $name (1..4)) "'$name' arrived" }
    }

    Write-Rig '---- what each lock refuses here, by hand'
    $tags = @{}
    foreach ($follower in $followers) {
        Lock-List $follower 'Mine' 'remove' 'own'
        $mine = Find-Index $follower 'Mine' 'own'
        Assert-Refused $follower 'removeitems' @("$mine", '0', '1') 'to take a track out of a playlist whose lock refuses removal'
        Add-Items $follower $mine (Tracks 'Mine' 3)
        Assert-List $follower 'Mine' (Tracks 'Mine' 1, 2, 3) 'the same lock lets a track in' 5 'own'
        $refusals = Unlock-List $follower 'Mine' 'own'
        Assert-Rig ($refusals -eq 1) "$($follower.Name): that lock was asked and refused once ($refusals)"
        [void](Invoke-Driver $follower 'removeitems' @("$mine", '2', '1'))
        Assert-List $follower 'Mine' (Tracks 'Mine' 1, 2) 'without the lock the track goes' 5 'own'

        Lock-List $follower 'No removing' 'remove' 'mirror'
        Assert-Refused $follower 'removeitems' @("$(Find-Index $follower 'No removing')", '0', '1') "to take a track out of 'No removing'"
        Lock-List $follower 'No adding' 'add' 'mirror'
        Assert-Refused $follower 'additems' @("$(Find-Index $follower 'No adding')", 'end', "0`t$(Tracks 'No adding' 9)") "to put a track into 'No adding'"
        Lock-List $follower 'No renaming' 'rename' 'mirror'
        Assert-Refused $follower 'rename' @("$(Find-Index $follower 'No renaming')", 'Another name') "to rename 'No renaming'"
        Lock-List $follower 'No deleting' 'removeplaylist' 'mirror'
        Assert-Refused $follower 'remove' @("$(Find-Index $follower 'No deleting')") "to delete 'No deleting'"
        foreach ($name in $names) { $tags["$($follower.Name) $name"] = (Get-List $follower $name 'mirror').Tag }
        [void](Get-ConsoleLines $follower -Clear)
    }

    Write-Rig '---- the leader removes a track, adds one, renames one and deletes one'
    [void](Invoke-Driver $leader 'removeitems' @("$(Find-Index $leader 'No removing')", '0', '1'))
    Add-Items $leader (Find-Index $leader 'No adding') (Tracks 'No adding' 5)
    [void](Invoke-Driver $leader 'rename' @("$(Find-Index $leader 'No renaming')", 'Renamed'))
    [void](Invoke-Driver $leader 'remove' @("$(Find-Index $leader 'No deleting')"))
    Add-Items $leader (Find-Index $leader 'Free 1') (Tracks 'Free 1' 5)
    foreach ($follower in $followers) { Assert-List $follower 'Free 1' (Tracks 'Free 1' (1..5)) 'a mirror without a lock takes its change' }
    Start-Sleep -Seconds 6
    Add-Items $leader (Find-Index $leader 'Free 2') (Tracks 'Free 2' 5)
    foreach ($follower in $followers) { Assert-List $follower 'Free 2' (Tracks 'Free 2' (1..5)) 'and once more' }
    Start-Sleep -Seconds 2
    foreach ($follower in $followers) {
        foreach ($name in 'No removing', 'No adding', 'No renaming', 'No deleting') {
            $list = Get-List $follower $name 'mirror'
            $same = (Test-Same $list (Tracks $name (1..4)) 'mirror') -and $list.Tag -ceq $tags["$($follower.Name) $name"]
            Assert-Rig $same "$($follower.Name): '$name' is left as it was while it is locked ($(Seen $list))"
            $said = Get-LineCount $follower ($say.LogLocked -f $name)
            Assert-Rig ($said -eq 1) "$($follower.Name): the console says once that '$name' is locked ($said)"
        }
        Assert-Rig (-not (Test-List $follower 'Renamed')) "$($follower.Name): no second mirror under the leader's new name"
        Assert-NoCopies $follower 'nothing was copied'
    }

    Write-Rig '---- the locks go'
    foreach ($follower in $followers) {
        foreach ($name in 'No removing', 'No adding', 'No renaming', 'No deleting') {
            $refusals = Unlock-List $follower $name 'mirror'
            Assert-Rig ($refusals -eq 1) "$($follower.Name): the follower did not even try to change '$name': its lock refused only the call made by hand ($refusals)"
        }
    }
    foreach ($follower in $followers) {
        Assert-List $follower 'No removing' (Tracks 'No removing' 2, 3, 4) 'once unlocked, the track the leader removed goes'
        Assert-List $follower 'No adding' (Tracks 'No adding' (1..5)) 'once unlocked, the track the leader added arrives'
        Assert-List $follower 'Renamed' (Tracks 'No renaming' (1..4)) 'once unlocked, the mirror takes the leader''s name'
        Assert-Rig (-not (Test-List $follower 'No renaming')) "$($follower.Name): the old name is gone"
        Assert-Rig (Wait-RigUntil { -not (Test-List $follower 'No deleting') } 20) "$($follower.Name): once unlocked, the mirror the leader deleted goes"
        $saved = @((Find-Backups $follower $reason.Deleting) | ForEach-Object { $_.Files } | ForEach-Object { $_.Name })
        Assert-Rig ($saved.Count -eq 1 -and $saved[0] -like '*No deleting*') "$($follower.Name): it was saved to a backup first ($($saved -join ', '))"
        $difference = Get-MirrorDifference $leader $follower
        Assert-Rig ($difference -eq '') "$($follower.Name): every mirror is in step with the leader$(Show-Difference $difference)"
        Assert-NoCopies $follower 'nothing was copied'
    }
    Close-Rigs (@($leader) + $followers)
} catch {
    Assert-Rig $false "locks stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'locks-stopped.png')
} finally {
    Complete-RigRun $Out
}

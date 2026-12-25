#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$port = 48381
$hidden = @(1..6 | ForEach-Object { "Hidden $_" })

function Set-Ignored($rig, [string]$text, [string]$what) {
    Assert-Rig (Open-UnisonPage $rig) "$($rig.Name): the page opens"
    Assert-Rig ((Set-PageTyped $rig $idIgnore $text) -and (Push-RigApply $rig)) "$($rig.Name): $what"
    Assert-Rig (Close-UnisonPage $rig) "$($rig.Name): the page closes"
}

try {
    $leader = New-Instance 'unshare-leader-2.26.3-x64' '2.26.3-x64'
    $followers = @((New-Instance 'unshare-follower-1.6.20' '1.6.20'), (New-Instance 'unshare-follower-2.26.3-x86' '2.26.3-x86'))
    foreach ($name in $hidden + @('Auto', 'Free')) { [void](Add-Playlist $leader $name (Tracks $name (1..3))) }
    foreach ($follower in $followers) { [void](Add-Playlist $follower 'Mine' @(Mine 'm1')) }
    Start-Following $leader $followers $port

    Write-Rig '---- six names go on the leader''s never-sync list at once, and one playlist becomes an autoplaylist'
    Set-Ignored $leader "$defaultIgnore`r`n$($hidden -join "`r`n")" 'six names put on the never-sync list'
    [void](Invoke-Driver $leader 'autoplaylist' @("$(Find-Index $leader 'Auto')", '%path% HAS nothing-has-this'))
    foreach ($follower in $followers) {
        foreach ($name in $hidden + @('Auto')) { Assert-List $follower $name (Tracks $name (1..3)) "'$name' is an ordinary playlist now, with its tracks" 25 'own' }
        $status = Read-Status $follower
        Assert-Rig ($status -like $say.Connected -and $status -notlike $say.WaitingAny) "$($follower.Name): nothing is asked: '$status'"
        Assert-Rig ((Find-Backups $follower $reason.Deleting).Count -eq 0) "$($follower.Name): nothing was saved before deleting, since nothing is deleted"
    }
    Add-Items $leader (Find-Index $leader 'Hidden 1') (Tracks 'Hidden 1' 4)
    Add-Items $leader (Find-Index $leader 'Free') (Tracks 'Free' 4)
    foreach ($follower in $followers) {
        Assert-List $follower 'Free' (Tracks 'Free' (1..4)) 'a shared playlist goes on'
        Assert-Stays $follower 'Hidden 1' (Tracks 'Hidden 1' (1..3)) 'the one not shared any more has stopped' 3 'own'
    }

    Write-Rig '---- shared again: five with the same tracks, one with another track more'
    Set-Ignored $leader $defaultIgnore 'the six names taken off the never-sync list'
    foreach ($follower in $followers) {
        foreach ($name in $hidden[1..5]) { Assert-List $follower $name (Tracks $name (1..3)) "'$name' is a mirror again" 25 }
        Assert-Rig (Wait-RigUntil { (Read-Status $follower) -like ($say.Waiting -f 1) } 15) "$($follower.Name): the one that differs is asked about: '$(Read-Status $follower)'"
        Assert-List $follower 'Hidden 1' (Tracks 'Hidden 1' (1..3)) 'and stays as it is until then' 5 'own'
        foreach ($name in $hidden) { Assert-Rig ((Find-Lists $follower $name).Count -eq 1) "$($follower.Name): there is one '$name'" }
    }
    [void](Invoke-Driver $leader 'removeitems' @("$(Find-Index $leader 'Hidden 1')", '3', '1'))
    Add-Items $leader (Find-Index $leader 'Hidden 2') (Tracks 'Hidden 2' 4)
    foreach ($follower in $followers) {
        Assert-List $follower 'Hidden 1' (Tracks 'Hidden 1' (1..3)) 'with the same tracks again it is a mirror without an answer'
        Assert-List $follower 'Hidden 2' (Tracks 'Hidden 2' (1..4)) 'a mirror again takes changes again'
        Assert-List $follower 'Auto' (Tracks 'Auto' (1..3)) 'the one that became an autoplaylist is still my own' 5 'own'
        Assert-Rig ((Get-LocalCopies $follower).Count -eq 0) "$($follower.Name): there is no local copy of anything"
    }
    Close-Rigs (@($leader) + $followers)
} catch {
    Assert-Rig $false "unshare stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'unshare-stopped.png')
} finally {
    Complete-RigRun $Out
}

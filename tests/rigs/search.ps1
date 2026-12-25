#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$port = 48371

function Start-Search($rig, [string]$what) {
    Assert-Rig (Open-UnisonPage $rig) "$($rig.Name): the page opens"
    $chosen = Set-PageChoice $rig $idRole $roleFollower
    Assert-Rig ($chosen -and (Push-RigApply $rig)) "$($rig.Name): $what"
}

function Set-Address($rig, [string]$address) {
    Assert-Rig ((Enter-Address $rig $address) -and (Push-RigApply $rig)) "$($rig.Name): '$address' typed and applied"
}

try {
    $leader = New-Instance 'search-leader-2.26.3-x64' '2.26.3-x64'
    $second = New-Instance 'search-second-1.6.20' '1.6.20'
    $followers = @((New-Instance 'search-follower-1.6.20' '1.6.20'), (New-Instance 'search-follower-2.26.3-x86' '2.26.3-x86'))
    [void](Add-Playlist $leader 'Rock' (Tracks 'Rock' (1..3)))
    [void](Add-Playlist $leader 'Jazz' (Tracks 'Jazz' (1..3)))
    [void](Add-Playlist $second 'Other' (Tracks 'Other' (1..3)))
    foreach ($follower in $followers) {
        [void](Add-Playlist $follower 'Mine' @(Mine 'm1'))
        [void](Add-Playlist $follower 'Rock' (Tracks 'Rock' (1..3)))
        $follower.Own = Get-Lists $follower
    }

    Write-Rig '---- Follower applied with nothing chosen while no leader is there; then one comes up'
    foreach ($follower in $followers) { Start-Search $follower 'Follower applied at once, with no leader chosen' }
    Start-Sleep -Seconds 4
    foreach ($follower in $followers) {
        $status = Get-Status $follower
        Assert-Rig ($status -notlike $say.Connected -and $status -notlike $say.PressApply) "$($follower.Name): it looks for a leader by itself: '$status'"
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
    }
    Set-Leader $leader $port 'Search one'
    foreach ($follower in $followers) {
        Assert-Rig (Open-UnisonPage $follower) "$($follower.Name): the page opens"
        Assert-Follows $follower "127.0.0.1:$port" 45
        $alone = (Get-Status $follower) -like $say.Connected
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
        if (-not $alone) {
            Note "$($follower.Name): the leader is now chosen by hand, so that the steps after this one can run"
            Set-Follower $follower $port
        }
        Assert-Mirrors $leader $follower 'the playlists of the only leader arrived'
        $saved = Find-Backups $follower $reason.Following
        $held = if ($saved.Count) { Compare-RigLists $follower.Own $saved[0].Files.ToArray() } else { 'no backup' }
        Assert-Rig ($saved.Count -eq 1 -and $held -eq '') "$($follower.Name): one backup was made first, with every playlist as it was before ($($saved.Count))$(Show-Difference $held)"
    }

    Write-Rig '---- the leader moves to another port, wants a key, and moves again without one'
    $place = $port + 1
    Set-Leader $leader $place 'Search one'
    foreach ($follower in $followers) { Assert-Rig (Wait-RigUntil { (Get-LineCount $follower "*connected to the leader*:$place*") -gt 0 } 45) "$($follower.Name): found the leader on port $place" }
    Set-Leader $leader $place 'Search one' 'a key'
    foreach ($follower in $followers) { Assert-Rig (Wait-RigUntil { (Read-Status $follower) -like $say.KeyRefused } 30) "$($follower.Name): it says that a key is needed: '$(Read-Status $follower)'" }
    $place = $port + 2
    Assert-Rig (Open-UnisonPage $leader) "$($leader.Name): the page opens"
    Assert-Rig ((Set-PageTyped $leader $idKey '') -and (Set-PageText $leader $idPort "$place") -and (Push-RigApply $leader)) "$($leader.Name): the key is gone again, now on port $place"
    Assert-Rig (Wait-Status $leader ($say.Listening -f $place) 30) "$($leader.Name) listens: '$(Get-Status $leader)'"
    Assert-Rig (Close-UnisonPage $leader) "$($leader.Name): the page closes"
    Add-KnownLeader $place 'Search one'
    foreach ($follower in $followers) { Assert-Rig (Wait-RigUntil { (Get-LineCount $follower "*connected to the leader*:$place*") -gt 0 } 50) "$($follower.Name): found the leader on port $place although it had refused before" }

    Write-Rig '---- typed addresses'
    foreach ($follower in $followers) {
        Assert-Rig (Open-UnisonPage $follower) "$($follower.Name): the page opens"
        foreach ($address in '192.168.1', 'nonsense name', "127.0.0.1:$($place)x") {
            Set-Address $follower $address
            Assert-Rig (Wait-Status $follower ($say.BadAddress -f $address) 6) "$($follower.Name): it is told at once that this is no address: '$(Get-Status $follower)'"
        }
        Set-Address $follower "localhost:$place"
        Assert-Follows $follower "localhost:$place" 20
        Set-PageChoice $follower $idRole $roleOff | Out-Null
        Assert-Rig (Push-RigApply $follower) "$($follower.Name): Off applied"
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
    }

    Write-Rig '---- two leaders'
    Set-Leader $second ($port + 5) 'Search two'
    $fresh = @((New-Instance 'search-fresh-1.6.20' '1.6.20'), (New-Instance 'search-fresh-2.26.3-x64' '2.26.3-x64'))
    foreach ($follower in $fresh) {
        [void](Add-Playlist $follower 'Mine' @(Mine 'm1'))
        $follower.Own = Get-Lists $follower
        Start-Search $follower 'Follower applied at once, with two leaders there'
    }
    foreach ($follower in $fresh) {
        Assert-Rig (Wait-Status $follower $say.PickLeader 20) "$($follower.Name): the page says to pick one: '$(Get-Status $follower)'"
        Start-Sleep -Seconds 3
        Assert-Rig ((Get-Status $follower) -like $say.PickLeader -and (Compare-RigLists $follower.Own (Get-Lists $follower)) -eq '') "$($follower.Name): it follows none of them"
    }
    $picks, $waits = $fresh
    [void](Push-PageButton $picks $idSearch)
    $label = Select-RigLeader $picks 'Search two' 10
    Assert-Rig ((Get-Status $picks) -like $say.PressApply) "$($picks.Name): with '$label' picked the page says to press Apply: '$(Get-Status $picks)'"
    Assert-Rig (Push-RigApply $picks) "$($picks.Name): '$label' picked and applied"
    Assert-Follows $picks "127.0.0.1:$($port + 5)" 20
    Assert-Rig (Close-UnisonPage $picks) "$($picks.Name): the page closes"
    Assert-Mirrors $second $picks 'the playlists of the one that was picked arrived'
    Set-RoleOff $leader
    Assert-Follows $waits "127.0.0.1:$($port + 5)" 50
    Assert-Rig (Close-UnisonPage $waits) "$($waits.Name): the page closes"
    Assert-Mirrors $second $waits 'once only one leader is left, the other follower follows it by itself'

    Write-Rig '---- the discovery port of a running leader changes, first left alone, then with Apply'
    $asked = $picks.Discovery
    foreach ($way in 'left alone', 'with Apply') {
        $asked += 1000
        Set-RigDiscovery $second $asked
        Set-RigDiscovery $picks $asked
        if ($way -eq 'with Apply') {
            Assert-Rig (Open-UnisonPage $second) "$($second.Name): the page opens"
            Assert-Rig ((Set-PageTyped $second $idName 'Search two, named again') -and (Push-RigApply $second)) "$($second.Name): Apply pressed"
            Assert-Rig (Wait-Status $second ($say.Listening -f ($port + 5)) 20) "$($second.Name) listens: '$(Get-Status $second)'"
            Assert-Rig (Close-UnisonPage $second) "$($second.Name): the page closes"
            Add-KnownLeader ($port + 5) 'Search two, named again'
        }
        Assert-Rig (Open-UnisonPage $picks) "$($picks.Name): the page opens"
        $found = Wait-RigUntil {
            [void](Push-PageButton $picks $idSearch)
            Start-Sleep -Seconds 2
            (Get-Status $picks) -like $say.SearchOne
        } 45
        Assert-Rig $found "$($picks.Name): with port $asked on both, ${way}, the search finds the leader without a restart: '$(Get-Status $picks)'"
        Assert-Rig (Close-UnisonPage $picks) "$($picks.Name): the page closes"
    }
    Close-Rigs (@($leader, $second) + $followers + $fresh)
} catch {
    Assert-Rig $false "search stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'search-stopped.png')
} finally {
    Complete-RigRun $Out
}

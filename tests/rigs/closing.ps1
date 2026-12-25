#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$port = 48331
$many = 3000
$music = Join-Path $rigFolder 'closing-music'

function Get-Read($rig, [string]$name) {
    $answer = Invoke-Driver $rig 'infoloaded' @("$(Find-Index $rig $name)") 60
    return [int](Get-Field $answer 'loaded')
}

function Move-LastToTop($rig, [string]$name) {
    [void](Invoke-Driver $rig 'moveitem' @("$(Find-Index $rig $name)", '4', '0'))
}

try {
    New-Item -ItemType Directory -Force $music | Out-Null
    New-Wav (Join-Path $music 'one.wav') 0.02
    $bytes = [IO.File]::ReadAllBytes((Join-Path $music 'one.wav'))
    $files = @(1..$many | ForEach-Object { Join-Path $music ('{0:D4}.wav' -f $_) })
    foreach ($file in $files) { [IO.File]::WriteAllBytes($file, $bytes) }

    $leader = New-Instance 'closing-leader-2.26.3-x86' '2.26.3-x86'
    $followers = @((New-Instance 'closing-follower-1.6.20' '1.6.20'), (New-Instance 'closing-follower-2.26.3-x64' '2.26.3-x64'))
    foreach ($name in 'Apply', 'Off', 'Closed') { [void](Add-Playlist $leader $name (Tracks $name (1..5))) }
    foreach ($follower in $followers) { [void](Add-Playlist $follower 'Mine' @(Mine 'm1')) }
    Start-Following $leader $followers $port

    Write-Rig '---- a track moved and Apply pressed at once'
    foreach ($follower in $followers) {
        Assert-Rig (Open-UnisonPage $follower) "$($follower.Name): the page opens"
        [void](Set-PageTyped $follower $idName "named $($follower.Name)")
        Move-LastToTop $follower 'Apply'
        Assert-Rig (Push-RigApply $follower) "$($follower.Name): Apply pressed right after the move"
        Assert-Follows $follower "127.0.0.1:$port"
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
    }
    foreach ($follower in $followers) {
        Assert-Stays $follower 'Apply' (Tracks 'Apply' 5, 1, 2, 3, 4) 'the move is kept in the mirror' 4
        Assert-NoCopies $follower 'Apply made no copy of it'
    }

    Write-Rig '---- a track moved and Off applied at once, then Follower again'
    foreach ($follower in $followers) {
        Assert-Rig (Open-UnisonPage $follower) "$($follower.Name): the page opens"
        [void](Set-PageChoice $follower $idRole $roleOff)
        Move-LastToTop $follower 'Off'
        Assert-Rig (Push-RigApply $follower) "$($follower.Name): Off applied right after the move"
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
        Set-Follower $follower $port
    }
    foreach ($follower in $followers) {
        Assert-Stays $follower 'Off' (Tracks 'Off' 5, 1, 2, 3, 4) 'the move is kept in the mirror' 4
        Assert-NoCopies $follower 'Off and Follower again made no copy of it'
    }

    Write-Rig '---- a track moved and foobar2000 closed at once'
    foreach ($follower in $followers) {
        Move-LastToTop $follower 'Closed'
        $stopped = Stop-Rig $follower
        Assert-Rig $stopped.Clean "$($follower.Name) closes cleanly right after the move ($($stopped.Milliseconds) ms)"
        Assert-Rig ((Start-Rig $follower) -ge 0) "$($follower.Name) started again"
        Wait-Follows $follower
    }
    foreach ($follower in $followers) {
        Assert-Stays $follower 'Closed' (Tracks 'Closed' 5, 1, 2, 3, 4) 'the move is kept in the mirror' 4
        foreach ($name in 'Apply', 'Off') { Assert-List $follower $name (Tracks $name 5, 1, 2, 3, 4) "'$name' has kept its move too" }
        Assert-NoCopies $follower 'closing made no copy of it'
    }
    foreach ($name in 'Apply', 'Off', 'Closed') { Add-Items $leader (Find-Index $leader $name) (Tracks $name 6) }
    foreach ($follower in $followers) {
        foreach ($name in 'Apply', 'Off', 'Closed') { Assert-List $follower $name (Tracks $name 5, 6, 1, 2, 3, 4) "'$name' takes the leader's next track beside its neighbour" }
        Assert-NoCopies $follower 'still no copy'
    }

    Write-Rig "---- $many new tracks: the role stops while their tags are still to be read"
    foreach ($follower in $followers) {
        Assert-Rig (Open-UnisonPage $follower) "$($follower.Name): the page opens"
        [void](Set-PageChoice $follower $idRole $roleOff)
    }
    [void](Add-Playlist $leader 'Tags' @($files | ForEach-Object { "file://$_" }))
    foreach ($follower in $followers) {
        Assert-Rig (Wait-RigUntil { (Get-Count $follower 'Tags') -eq $many } 60) "$($follower.Name): the new playlist arrived"
        Assert-Rig (Push-RigApply $follower) "$($follower.Name): Off applied as it arrived"
        $read = Get-Read $follower 'Tags'
        Assert-Rig ($read -lt $many) "$($follower.Name): tags were still waiting then ($read of $many read)"
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
    }
    $stopped = Stop-Rig $followers[0]
    Assert-Rig $stopped.Clean "$($followers[0].Name) closes cleanly"
    Assert-Rig ((Start-Rig $followers[0]) -ge 0) "$($followers[0].Name) started again"
    foreach ($follower in $followers) { Set-Follower $follower $port }
    foreach ($follower in $followers) {
        $done = Wait-RigUntil { (Get-Read $follower 'Tags') -eq $many } 60
        Assert-Rig $done "$($follower.Name): once it follows again the waiting tags are read ($(Get-Read $follower 'Tags') of $many)"
    }
    Close-Rigs (@($leader) + $followers)
} catch {
    Assert-Rig $false "closing stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'closing-stopped.png')
} finally {
    Remove-Item $music -Recurse -Force -ErrorAction SilentlyContinue
    Complete-RigRun $Out
}

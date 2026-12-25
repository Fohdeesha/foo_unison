#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$port = 48391
$music = Join-Path $rigFolder 'playing-music'
$files = @(1..10 | ForEach-Object { 'file://' + (Join-Path $music ('{0:D2}.wav' -f $_)) })

function Get-Number([string]$path) {
    return [IO.Path]::GetFileNameWithoutExtension($path)
}

function Read-Place($rig, [int]$index) {
    $list = (Get-Lists $rig)[$index]
    $focus = Get-Field (Invoke-Driver $rig 'selected' @("$index")) 'focus'
    $selected = Get-Field (Invoke-Driver $rig 'selected' @("$index")) 'selected'
    $playing = Invoke-Driver $rig 'playingitem'
    $named = { param([string]$places) return (@($places -split ',' | ForEach-Object { if ($_ -eq 'none') { 'none' } else { Get-Number $list.Paths[[int]$_] } }) -join ',') }
    $item = Get-Field $playing 'item'
    $same = (Get-Field $playing 'playlist') -eq "$index"
    return "focus on $(& $named $focus), selected $(& $named $selected), playing $(if ($same) { & $named $item } else { "in playlist $(Get-Field $playing 'playlist')" }) at place $item"
}

function Read-Next($rig) {
    [void](Invoke-Driver $rig 'next')
    [void](Wait-RigUntil { (Get-Number (Get-Field (Invoke-Driver $rig 'playingitem') 'path')) -ne '05' } 5)
    return (Get-Number (Get-Field (Invoke-Driver $rig 'playingitem') 'path'))
}

function Start-Playing($rig, [int]$index) {
    [void](Invoke-Driver $rig 'play' @("$index", '4'))
    $started = Wait-RigUntil { (Get-Number (Get-Field (Invoke-Driver $rig 'playingitem') 'path')) -eq '05' } 10
    [void](Invoke-Driver $rig 'select' @("$index", '6', '7'))
    return $started
}

try {
    New-Item -ItemType Directory -Force $music | Out-Null
    foreach ($n in 1..10) { New-Wav (Join-Path $music ('{0:D2}.wav' -f $n)) 120 }
    $leader = New-Instance 'playing-leader-2.26.3-x86' '2.26.3-x86'
    $followers = @((New-Instance 'playing-follower-1.6.20' '1.6.20'), (New-Instance 'playing-follower-2.26.3-x64' '2.26.3-x64'))
    $changes = @(
        @{ Name = 'One moved'; Verb = 'moveitem'; Arguments = @('0', '9'); What = 'moves track 01 to the end'; Order = @(2, 3, 4, 5, 6, 7, 8, 9, 10, 1) },
        @{ Name = 'Turned round'; Verb = 'reverse'; Arguments = @(); What = 'turns the playlist round'; Order = @(10, 9, 8, 7, 6, 5, 4, 3, 2, 1) },
        @{ Name = 'Playing one moved'; Verb = 'moveitem'; Arguments = @('4', '0'); What = 'moves the playing track 05 to the top'; Order = @(5, 1, 2, 3, 4, 6, 7, 8, 9, 10) }
    )
    foreach ($change in $changes) { [void](Add-Playlist $leader $change.Name $files) }
    foreach ($follower in $followers) {
        [void](Add-Playlist $follower 'Mine' @(Mine 'm1'))
        Assert-Rig ((Invoke-Driver $follower 'nulloutput')[0] -eq 'set') "$($follower.Name): plays into foobar2000's Null Output"
    }
    Start-Following $leader $followers $port

    foreach ($change in $changes) {
        Write-Rig "---- the leader $($change.What) while the followers play it"
        $order = [string[]]@($change.Order | ForEach-Object { $files[$_ - 1] })
        $byHand = @{}
        foreach ($follower in $followers) {
            $own = Add-Playlist $follower "Own $($change.Name)" $files
            Assert-Rig (Start-Playing $follower $own) "$($follower.Name): my own playlist with the same tracks plays 05"
            [void](Invoke-Driver $follower $change.Verb (@("$own") + $change.Arguments))
            Start-Sleep -Milliseconds 500
            $byHand[$follower.Name] = @((Read-Place $follower $own), (Read-Next $follower))
            [void](Invoke-Driver $follower 'stop')
            $mirror = Find-Index $follower $change.Name 'mirror'
            Assert-Rig (Start-Playing $follower $mirror) "$($follower.Name): the mirror plays 05"
        }
        [void](Invoke-Driver $leader $change.Verb (@("$(Find-Index $leader $change.Name)") + $change.Arguments))
        foreach ($follower in $followers) {
            Assert-List $follower $change.Name $order 'the leader''s change arrived in the mirror'
            Start-Sleep -Milliseconds 500
            $mirror = Find-Index $follower $change.Name 'mirror'
            $seen = Read-Place $follower $mirror
            Assert-Rig ($seen -ceq $byHand[$follower.Name][0]) "$($follower.Name): focus, selection and the playing track are as after the same change by hand ('$seen', by hand '$($byHand[$follower.Name][0])')"
            $next = Read-Next $follower
            Assert-Rig ($next -ceq $byHand[$follower.Name][1]) "$($follower.Name): Next plays what it plays after the same change by hand ('$next', by hand '$($byHand[$follower.Name][1])')"
            [void](Invoke-Driver $follower 'stop')
        }
    }
    Close-Rigs (@($leader) + $followers)
} catch {
    Assert-Rig $false "playing stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'playing-stopped.png')
} finally {
    Complete-RigRun $Out
}

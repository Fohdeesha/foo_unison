#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$port = 48321

function Edit-List($rig, [string]$name, [string]$what, [int[]]$items = @()) {
    if ($what -in 'undo', 'redo') {
        $window = [RigScreen]::MainWindow([uint32]$rig.Process.Id)
        if (-not (Wait-RigUntil { [RigScreen]::Front($window) } 5)) { Note "$($rig.Name): the main window is not in front: $([RigScreen]::Foreground())" }
    }
    $place = "$(Find-Index $rig $name)"
    [void](Invoke-Driver $rig 'activate' @($place))
    $answer = Invoke-Driver $rig 'byhand' (@($place, $what) + @($items | ForEach-Object { "$_" }))
    if ($what -in 'undo', 'redo') { Note "$($rig.Name): $what of '$name': $($answer -join ', ' -replace "`t", ' ') -> $(Short (Get-List $rig $name).Paths)" }
}

function Assert-Word($rig, [string]$when, [hashtable]$expected) {
    $panel = Open-Panel $rig
    Test-Column $rig.Name $when $panel $expected
    Close-Panel $rig
}

try {
    $leader = New-Instance 'undo-leader-2.26.3-x64' '2.26.3-x64'
    $followers = @((New-Instance 'undo-follower-1.6.20' '1.6.20'), (New-Instance 'undo-follower-2.26.3-x86' '2.26.3-x86'))
    foreach ($name in 'Removed', 'Moved', 'Added') { [void](Add-Playlist $leader $name (Tracks $name (1..5))) }
    foreach ($follower in $followers) { [void](Add-Playlist $follower 'Mine' @(Mine 'm1')) }
    Start-Following $leader $followers $port

    Write-Rig '---- a track taken out, one moved and one put in, each with foobar2000''s own commands; then the leader adds one'
    foreach ($follower in $followers) {
        Edit-List $follower 'Removed' 'remove' 1
        Edit-List $follower 'Moved' 'up' 4
        $added = Find-Index $follower 'Added'
        [void](Invoke-Driver $follower 'undobackup' @("$added"))
        Add-Items $follower $added @(Mine 'added')
    }
    foreach ($follower in $followers) {
        Assert-Stays $follower 'Removed' (Tracks 'Removed' 1, 3, 4, 5) 'the removed track stays out' 3
        Assert-List $follower 'Moved' (Tracks 'Moved' 1, 2, 3, 5, 4) 'the moved track stays where it was put'
        Assert-Word $follower 'after the edits' @{ Removed = $sync.Edited; Moved = $sync.Edited; Added = $sync.Edited }
    }
    foreach ($name in 'Removed', 'Moved', 'Added') { Add-Items $leader (Find-Index $leader $name) (Tracks $name 6) }
    foreach ($follower in $followers) {
        Assert-List $follower 'Removed' (Tracks 'Removed' 1, 3, 4, 5, 6) 'the leader''s new track arrives in the one with a track out'
        Assert-List $follower 'Moved' (Tracks 'Moved' 1, 2, 3, 5, 6, 4) 'the leader''s new track arrives next to its neighbour'
        Assert-List $follower 'Added' (@(Tracks 'Added' (1..5)) + @(Mine 'added') + @(Tracks 'Added' 6)) 'the leader''s new track arrives in the one with a track of mine'
    }

    Write-Rig '---- undo'
    foreach ($follower in $followers) { foreach ($name in 'Removed', 'Moved', 'Added') { Edit-List $follower $name 'undo' } }
    foreach ($follower in $followers) {
        foreach ($name in 'Removed', 'Moved', 'Added') {
            Assert-List $follower $name (Tracks $name (1..6)) "undone, '$name' is exactly the leader's, its newer track included"
            Assert-Stays $follower $name (Tracks $name (1..6)) "'$name' stays so" 2
        }
        Assert-Word $follower 'after the undo' @{ Removed = $sync.Synced; Moved = $sync.Synced; Added = $sync.Synced }
        Assert-NoCopies $follower 'an undo makes no copy'
    }

    Write-Rig '---- redo'
    foreach ($follower in $followers) { foreach ($name in 'Removed', 'Moved', 'Added') { Edit-List $follower $name 'redo' } }
    foreach ($follower in $followers) {
        Assert-List $follower 'Removed' (Tracks 'Removed' 1, 3, 4, 5, 6) 'redone, the track is out again and the leader''s new one stays'
        Assert-List $follower 'Moved' (Tracks 'Moved' 1, 2, 3, 5, 6, 4) 'redone, the track is moved again and the leader''s new one stays'
        Assert-List $follower 'Added' (@(Tracks 'Added' (1..5)) + @(Mine 'added') + @(Tracks 'Added' 6)) 'redone, my track is in again and the leader''s new one stays'
        Assert-Word $follower 'after the redo' @{ Removed = $sync.Edited; Moved = $sync.Edited; Added = $sync.Edited }
        Assert-NoCopies $follower 'a redo makes no copy'
    }

    Write-Rig '---- undo once more, then the leader goes on'
    foreach ($follower in $followers) { foreach ($name in 'Removed', 'Added') { Edit-List $follower $name 'undo' } }
    foreach ($name in 'Removed', 'Moved', 'Added') { Add-Items $leader (Find-Index $leader $name) (Tracks $name 7) }
    foreach ($follower in $followers) {
        Assert-List $follower 'Removed' (Tracks 'Removed' (1..7)) 'after a second undo the mirror follows the leader again'
        Assert-List $follower 'Added' (Tracks 'Added' (1..7)) 'after a second undo the mirror follows the leader again'
        Assert-List $follower 'Moved' (Tracks 'Moved' 1, 2, 3, 5, 6, 7, 4) 'the redone move holds and the next track arrives next to its neighbour'
        Assert-NoCopies $follower 'still no copy'
    }
    Close-Rigs (@($leader) + $followers)
} catch {
    Assert-Rig $false "undo stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'undo-stopped.png')
} finally {
    Complete-RigRun $Out
}

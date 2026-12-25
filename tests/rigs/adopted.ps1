#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$port = 48131

try {
    $leader = New-Instance 'adopted-leader-2.26.3-x64' '2.26.3-x64'
    $one = New-Instance 'adopted-follower-1.6.20' '1.6.20'
    $two = New-Instance 'adopted-follower-2.26.3-x86' '2.26.3-x86'
    $followers = @($one, $two)

    [void](Add-Playlist $leader 'Same' (Tracks 'Same' (1..5)))
    [void](Add-Playlist $leader 'Moved' (Tracks 'Moved' (1..3)))
    [void](Add-Playlist $leader 'Twice' (Tracks 'Twice' 1, 2, 1))
    foreach ($follower in $followers) { [void](Add-Playlist $follower 'Same' (Tracks 'Same' (1..5))) }

    Set-Leader $leader $port
    foreach ($follower in $followers) {
        $follower.Own = Get-Lists $follower
        Set-Follower $follower $port
        Assert-List $follower 'Same' (Tracks 'Same' (1..5)) 'its own identical Same was taken over as the mirror'
        Assert-List $follower 'Moved' (Tracks 'Moved' (1..3)) 'Moved arrived'
        Assert-List $follower 'Twice' (Tracks 'Twice' 1, 2, 1) 'Twice arrived'
    }

    Write-Rig '---- a track removed from a playlist that was taken over as a mirror, without a reconnect in between'
    foreach ($follower in $followers) { [void](Invoke-Driver $follower 'removeitems' @("$(Find-Index $follower 'Same' 'mirror')", '1', '1')) }
    Start-Sleep -Seconds 4
    foreach ($follower in $followers) { Assert-NoCopies $follower 'removing a track from a taken-over mirror is kept without a local copy, as the option says' }

    Write-Rig '---- a track removed, then put back at the end (a move in two steps)'
    foreach ($follower in $followers) { [void](Invoke-Driver $follower 'removeitems' @("$(Find-Index $follower 'Moved' 'mirror')", '1', '1')) }
    Start-Sleep -Seconds 3
    foreach ($follower in $followers) { Add-Items $follower (Find-Index $follower 'Moved' 'mirror') (Tracks 'Moved' 2) }
    Start-Sleep -Seconds 3
    foreach ($follower in $followers) { Assert-List $follower 'Moved' (Tracks 'Moved' 1, 3, 2) 'Moved shows my order' }
    Add-Items $leader (Find-Index $leader 'Moved') (Tracks 'Moved' 4)
    foreach ($follower in $followers) { Assert-List $follower 'Moved' (Tracks 'Moved' 1, 3, 4, 2) 'my move of track 2 to the end survives the leader''s next change, and the new track 4 sits next to 3, its neighbour on the leader' }

    Write-Rig '---- the later of two equal tracks removed'
    foreach ($follower in $followers) { [void](Invoke-Driver $follower 'removeitems' @("$(Find-Index $follower 'Twice' 'mirror')", '2', '1')) }
    Start-Sleep -Seconds 3
    foreach ($follower in $followers) { Assert-List $follower 'Twice' (Tracks 'Twice' 1, 2) 'Twice shows my removal' }
    Add-Items $leader (Find-Index $leader 'Twice') (Tracks 'Twice' 3)
    foreach ($follower in $followers) { Assert-List $follower 'Twice' (Tracks 'Twice' 1, 2, 3) 'the leader''s track 3 arrived and the first copy of track 1 stays first' }
    foreach ($follower in $followers) { Assert-NoCopies $follower 'all the kept edits are in the mirrors' }

    Close-Rigs @($leader, $one, $two)
} catch {
    Assert-Rig $false "adopted stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'adopted-stopped.png')
} finally {
    Complete-RigRun $Out
}

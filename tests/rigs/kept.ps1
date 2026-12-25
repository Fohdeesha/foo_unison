#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$port = 48091

function Show-Options($rig) {
    Assert-Rig (Open-UnisonPage $rig) "$($rig.Name): the page opens"
    $open = Open-Options $rig
    Assert-Rig $open "$($rig.Name): the mirror options window opened"
    return $open
}

function Hide-Options($rig) {
    Assert-Rig (Close-Options $rig 'OK') "$($rig.Name): OK closed the mirror options window"
}

try {
    $leader = New-Instance 'kept-leader-2.26.3-x64' '2.26.3-x64'
    $one = New-Instance 'kept-follower-1.6.20' '1.6.20'
    $two = New-Instance 'kept-follower-2.26.3-x86' '2.26.3-x86'
    $followers = @($one, $two)

    [void](Add-Playlist $leader 'Rock' (Tracks 'Rock' (1..5)))
    [void](Add-Playlist $leader 'Jazz' (Tracks 'Jazz' (1..4)))
    [void](Add-Playlist $leader 'Pop' (Tracks 'Pop' (1..3)))
    [void](Add-Playlist $leader 'Folk' (Tracks 'Folk' (1..3)))

    Write-Rig '---- a leader and two followers with the mirror options as they come (all on)'
    Set-Leader $leader $port
    foreach ($follower in $followers) {
        $follower.Own = Get-Lists $follower
        Set-Follower $follower $port
        Assert-List $follower 'Rock' (Tracks 'Rock' (1..5)) 'Rock arrived'
        Assert-List $follower 'Pop' (Tracks 'Pop' (1..3)) 'Pop arrived'
    }

    Write-Rig '---- on each follower: a track moved in Rock, one removed from Jazz, one added to Pop'
    $added = Mine 'added here'
    foreach ($follower in $followers) {
        [void](Invoke-Driver $follower 'moveitem' @("$(Find-Index $follower 'Rock')", '4', '0'))
        [void](Invoke-Driver $follower 'removeitems' @("$(Find-Index $follower 'Jazz')", '1', '1'))
        Add-Items $follower (Find-Index $follower 'Pop') @($added) '1'
    }
    Start-Sleep -Seconds 4
    foreach ($follower in $followers) {
        Assert-NoCopies $follower 'no local copy was made'
        Assert-List $follower 'Rock' (Tracks 'Rock' 5, 1, 2, 3, 4) 'Rock keeps my order and stays a mirror'
        Assert-List $follower 'Jazz' (Tracks 'Jazz' 1, 3, 4) 'Jazz stays a mirror without the track I removed'
        Assert-List $follower 'Pop' (@((Tracks 'Pop' 1)) + @($added) + @((Tracks 'Pop' 2, 3))) 'Pop stays a mirror with the track I added'
    }

    Write-Rig '---- the leader adds to Rock and Jazz and reverses Pop'
    Add-Items $leader (Find-Index $leader 'Rock') (Tracks 'Rock' 6)
    Add-Items $leader (Find-Index $leader 'Jazz') (Tracks 'Jazz' 5)
    [void](Invoke-Driver $leader 'reverse' @("$(Find-Index $leader 'Pop')"))
    foreach ($follower in $followers) {
        Assert-List $follower 'Rock' (Tracks 'Rock' 5, 6, 1, 2, 3, 4) 'the new Rock track sits after the track it follows on the leader, in my order'
        Assert-List $follower 'Jazz' (Tracks 'Jazz' 1, 3, 4, 5) 'the new Jazz track arrived and the removed one stayed out'
        Assert-List $follower 'Pop' (@((Tracks 'Pop' 3, 2, 1)) + @($added)) 'Pop took the leader''s new order with my track after its neighbour'
        Assert-NoCopies $follower 'still no local copy'
    }

    Write-Rig '---- the 1.6.20 follower is closed and started again; its changes are still kept'
    $stopped = Stop-Rig $one
    Assert-Rig $stopped.Clean "$($one.Name) closes cleanly ($($stopped.Milliseconds) ms)"
    Assert-Rig ((Start-Rig $one) -ge 0) "$($one.Name) started again"
    Wait-Follows $one
    Add-Items $leader (Find-Index $leader 'Rock') (Tracks 'Rock' 7)
    foreach ($follower in $followers) {
        Assert-List $follower 'Rock' (Tracks 'Rock' 5, 6, 7, 1, 2, 3, 4) 'after the restart my order holds and the leader''s next track arrives'
        Assert-List $follower 'Jazz' (Tracks 'Jazz' 1, 3, 4, 5) 'Jazz is as it was'
    }

    Write-Rig '---- Use the leader''s order, from the mirror options window'
    foreach ($follower in $followers) {
        if (Show-Options $follower) {
            Save-RigWindowShot $follower $titleOptions (Join-Path $Out "$($follower.Name)-options.png")
            Assert-Rig (Push-AskingButton $follower $titleOptions $idLeaderOrder) "$($follower.Name): Use the leader's order pressed"
            $asked = Read-Question $follower 'No'
            Assert-Rig ($asked -like ($say.AskLeaderOrder -f '1 mirror goes')) "$($follower.Name): it asks first and says how many mirrors it means: '$asked'"
            Assert-Stays $follower 'Rock' (Tracks 'Rock' 5, 6, 7, 1, 2, 3, 4) 'answered No, Rock keeps my order' 2
            Assert-Rig (Push-AskingButton $follower $titleOptions $idLeaderOrder) "$($follower.Name): Use the leader's order pressed again"
            $asked = Read-Question $follower 'Yes'
            Assert-Rig ($asked -ne '') "$($follower.Name): it asked first and was answered Yes"
            Assert-Rig (Wait-RigUntil { (Get-WindowText $follower $titleOptions $idResult) -like $say.BackInOrder } 10) "$($follower.Name): the window says '$(Get-WindowText $follower $titleOptions $idResult)'"
            Hide-Options $follower
        }
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
        Assert-List $follower 'Rock' (Tracks 'Rock' (1..7)) 'Rock is back in the leader''s order'
        Assert-List $follower 'Pop' (@((Tracks 'Pop' 3, 2, 1)) + @($added)) 'Pop keeps the track I added'
        Assert-List $follower 'Jazz' (Tracks 'Jazz' 1, 3, 4, 5) 'Jazz keeps the track I removed out'
    }

    Write-Rig '---- Make exact copies again, after a backup'
    $leaderLists = Get-Lists $leader
    foreach ($follower in $followers) {
        $changed = @((Get-Lists $follower) | Where-Object { $_.Mirror } | Where-Object {
            $mirror = $_
            $source = @($leaderLists | Where-Object { $_.Name -ceq $mirror.Name })
            $source.Count -ne 1 -or (($source[0].Paths -join '|') -cne ($mirror.Paths -join '|'))
        })
        Note "$($follower.Name): mirrors that differ from the leader before Make exact copies again: $(@($changed | ForEach-Object { "$($_.Name) ($(Short $_.Paths))" }) -join '; ')"
        if (Show-Options $follower) {
            Assert-Rig (Push-AskingButton $follower $titleOptions $idExact) "$($follower.Name): Make exact copies again pressed"
            $asked = Read-Question $follower 'Yes' 10
            Assert-Rig ($asked -like $say.AskExact) "$($follower.Name): the question was answered Yes: '$asked'"
            Assert-Rig (Wait-RigUntil { (Get-WindowText $follower $titleOptions $idResult) -like $say.BackToExact } 10) "$($follower.Name): the window says '$(Get-WindowText $follower $titleOptions $idResult)'"
            Hide-Options $follower
        }
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
        Assert-List $follower 'Jazz' (Tracks 'Jazz' (1..5)) 'Jazz is an exact copy again'
        Assert-List $follower 'Pop' (Tracks 'Pop' 3, 2, 1) 'Pop is an exact copy again'
        $saved = Find-Backups $follower $reason.Exact
        Assert-Rig ($saved.Count -eq 1) "$($follower.Name): one backup before making exact copies ($(@($saved | ForEach-Object { $_.Name }) -join ', '))"
        if ($saved.Count -eq 1) {
            $files = $saved[0].Files.ToArray()
            $unread = @($files | Where-Object { $_.Problem -ne '-' } | ForEach-Object { "$($_.Name): $($_.Problem)" })
            Assert-Rig ($unread.Count -eq 0) "$($follower.Name): every file of '$($saved[0].Name)' reads back ($($unread -join '; '))"
            $held = Compare-RigLists $changed $files
            Assert-Rig ($changed.Count -ge 1 -and $held -eq '') "$($follower.Name): '$($saved[0].Name)' holds exactly the $($changed.Count) mirrors that differed from the leader, each with the tracks it had before ($(@($files | ForEach-Object { "$($_.Name): $(Short $_.Paths)" }) -join '; '))$(Show-Difference $held)"
        }
    }

    Write-Rig '---- with moving tracks switched off, a move splits the mirror off as before'
    foreach ($follower in $followers) {
        if (Show-Options $follower) {
            Assert-Rig ([RigWindows]::SetChecked([uint32]$follower.Process.Id, $titleOptions, $idOrder, $false)) "$($follower.Name): moving tracks switched off"
            Hide-Options $follower
        }
        Assert-Rig (Push-RigApply $follower) "$($follower.Name): Apply"
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
        Assert-List $follower 'Folk' (Tracks 'Folk' (1..3)) 'Folk is in step before the move' 30
        [void](Invoke-Driver $follower 'moveitem' @("$(Find-Index $follower 'Folk')", '2', '0'))
        Assert-List $follower 'Folk (local)' (Tracks 'Folk' 3, 1, 2) 'the moved Folk was kept as Folk (local) in my order' 15 'own'
        $copy = Find-Lists $follower 'Folk (local)' 'own'
        Assert-Rig ($copy.Count -eq 1) "$($follower.Name): there is one Folk (local) ($($copy.Count))"
        Assert-List $follower 'Folk' (Tracks 'Folk' (1..3)) 'and the mirror Folk is back in the leader''s order'
        $follower.Own = @(@($follower.Own) + $copy)
        Assert-NoCopies $follower 'Folk (local) is the only playlist added'
    }

    Close-Rigs @($leader, $one, $two)
} catch {
    Assert-Rig $false "kept stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'kept-stopped.png')
} finally {
    Complete-RigRun $Out
}

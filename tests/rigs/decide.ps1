#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [string]$Only = ''
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

function Wait-Synced($main, $follower, [double]$seconds, [string[]]$except = @()) {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $expected = @((Get-Lists $main) | Where-Object { $ignored -notcontains $_.Name.ToLowerInvariant() -and $except -notcontains $_.Name })
    $difference = 'not compared'
    while ($watch.Elapsed.TotalSeconds -lt $seconds) {
        $difference = Get-RigFollowerDifference -Shared $expected -Own $follower.Own -Lists (Get-Lists $follower) -OwnMayBeAdopted:([bool]$follower.Adopting)
        if ($difference -eq '') { return $true }
        Start-Sleep -Milliseconds 300
    }
    Note "$($follower.Name) is not in step with the leader after $seconds s: $difference"
    return $false
}

function Add-Own($follower, $lists) {
    $follower.Own = @(@($follower.Own) + @($lists))
}

function Remove-Own($follower, [string]$name) {
    $follower.Own = @($follower.Own | Where-Object { $_.Name -cne $name })
}

function Rename-Own($follower, [string]$name, [string]$newName) {
    $follower.Own = @($follower.Own | ForEach-Object { if ($_.Name -ceq $name) { [pscustomobject]@{ Name = $newName; Entries = $_.Entries; Paths = $_.Paths } } else { $_ } })
}

function Test-Pair([string]$pair, [string]$mainBuild, [string]$followerBuild, [int]$port) {
    Write-Rig "---- $pair"
    $main = New-Instance "decide-main-$pair" $mainBuild
    $follower = New-Instance "decide-follower-$pair" $followerBuild
    try {
        [void](Add-Playlist $main 'Rock' (Tracks 'Rock' (1..3)))
        [void](Add-Playlist $main 'Jazz' (Tracks 'Jazz' (1..4)))
        [void](Add-Playlist $main 'Same' (Tracks 'Same' (1..2)))
        foreach ($letter in 'A', 'B', 'C') { [void](Add-Playlist $main "Clash $letter" (Tracks "Clash $letter main" (1..3))) }
        foreach ($n in 1..6) { [void](Add-Playlist $main "Del $n" (Tracks "Del $n" (1..2))) }
        foreach ($n in 1..4) { [void](Add-Playlist $main "Few $n" (Tracks "Few $n" (1..2))) }
        foreach ($n in 1..12) { [void](Add-Playlist $main ('Keep {0:D2}' -f $n) (Tracks "Keep $n" (1..3))) }
        [void](Add-Playlist $follower 'Same' (Tracks 'Same' (1..2)))
        foreach ($letter in 'A', 'B', 'C') { [void](Add-Playlist $follower "Clash $letter" (Tracks "Clash $letter mine" 1)) }
        [void](Add-Playlist $follower 'Mine' (Tracks 'Mine' (1..2)))

        Set-Leader $main $port
        $follower.Own = Get-Lists $follower
        $follower.Adopting = $true
        Assert-Rig (Open-UnisonPage $follower) 'the follower page opens'
        Assert-Rig ((Set-PageChoice $follower $idRole $roleFollower) -and (Enter-Address $follower "127.0.0.1:$port")) 'follower role chosen'
        Assert-Rig (Set-Options $follower $false $false $false) 'mirror options: moving, removing and adding tracks all split a mirror off, as this scenario tests'
        Assert-Rig (Push-RigApply $follower) 'follower role applied'
        Assert-Follows $follower "127.0.0.1:$port"

        $clashNames = @('Clash A', 'Clash B', 'Clash C')
        Assert-Rig (Wait-Synced $main $follower 60 $clashNames) 'everything without a clash is mirrored, none twice, and of the follower''s own playlists only those taken over are gone'
        $follower.Own = @((Get-Lists $follower) | Where-Object { -not $_.Mirror })
        $follower.Adopting = $false
        Note "${pair}: the follower's own playlists after the first sync: $(@($follower.Own | ForEach-Object { Get-RigListText $_ }) -join ', ')"
        $same = Find-Lists $follower 'Same'
        Assert-Rig ($same.Count -eq 1 -and $same[0].Mirror) 'an identical playlist of the same name became the mirror, without a question and without a second copy'
        foreach ($name in $clashNames) {
            $found = Find-Lists $follower $name
            Assert-Rig ($found.Count -eq 1 -and -not $found[0].Mirror -and $found[0].Paths.Count -eq 1) "'$name' with other tracks is left exactly as it was"
        }
        Assert-Rig (Wait-Status $follower ($say.Waiting -f 3) 10) "the page says three decisions are waiting: '$(Get-PageText $follower $idStatus)'"
        Save-RigWindowShot $follower $titlePage (Join-Path $Out "$pair-page-waiting.png")
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"

        Open-Decisions $follower
        Save-RigWindowShot $follower $titleDecisions (Join-Path $Out "$pair-decisions.png")
        Assert-Rig ((Get-Clashes $follower) -eq 3) 'the window lists three clashes'
        Assert-Rig (Push-Answer $follower $idClashList 0 $idKeep) 'Clash A: keep mine as a local copy'
        Assert-Rig (Wait-RigUntil { (Find-Lists $follower 'Clash A (local)').Count -eq 1 } 15) 'my playlist is now "Clash A (local)"'
        Rename-Own $follower 'Clash A' 'Clash A (local)'
        Assert-Rig (Wait-Synced $main $follower 20 @('Clash B', 'Clash C')) 'and a mirror took the name Clash A, with no other playlist added'
        $local = Find-Lists $follower 'Clash A (local)'
        Assert-Rig ($local.Count -eq 1 -and -not $local[0].Mirror -and $local[0].Paths.Count -eq 1) 'the local copy kept my one track'

        Assert-Rig ((Get-Clashes $follower) -eq 2) 'two clashes left'
        Assert-Rig (Push-Answer $follower $idClashList 0 $idReplace) 'Clash B: replace mine'
        Remove-Own $follower 'Clash B'
        Assert-Rig (Wait-Synced $main $follower 20 @('Clash C')) 'my Clash B became the mirror, with no copy of it left'
        Assert-Rig ((Find-Lists $follower 'Clash B').Count -eq 1) 'there is one Clash B'

        Assert-Rig (Push-Answer $follower $idClashList 0 $idSkip) 'Clash C: do not mirror it here'
        Assert-Rig (Wait-RigUntil { (Get-Clashes $follower) -eq 0 -and (Get-Skipped $follower) -eq 1 } 10) 'no clash left; Clash C is on the not-mirrored list'
        $mine = Find-Lists $follower 'Clash C'
        Assert-Rig ($mine.Count -eq 1 -and -not $mine[0].Mirror -and $mine[0].Paths.Count -eq 1) 'my Clash C is untouched'
        $status = Read-Status $follower
        Assert-Rig ($status -notlike $say.WaitingAny) "nothing is waiting any more: '$status'"

        Assert-Rig (Push-Answer $follower $idSkippedList 0 $idAgain) 'Mirror again for Clash C'
        Assert-Rig (Wait-RigUntil { (Get-Clashes $follower) -eq 1 } 15) 'it is a clash again, because mine still differs'
        Assert-Rig (Push-Answer $follower $idClashList 0 $idReplace) 'Clash C: replace mine'
        Remove-Own $follower 'Clash C'
        Assert-Rig (Wait-Synced $main $follower 20) 'every playlist of the leader is mirrored now, and the follower has only its own playlists besides'

        $rock = Find-Index $follower 'Rock' 'mirror'
        [void](Invoke-Driver $follower 'activate' @("$rock"))
        Add-Items $follower $rock @('file://D:\Music\Follower\added here.flac')
        Assert-Rig (Wait-RigUntil { (Find-Lists $follower 'Rock (local)').Count -eq 1 } 15) 'an edit to a mirror is kept as "Rock (local)"'
        $copy = Find-Lists $follower 'Rock (local)'
        if ($copy.Count -eq 1) { Assert-Rig ($copy[0].Paths.Count -eq 4 -and -not $copy[0].Mirror -and $copy[0].Flags -match 'a') "the copy holds my four tracks and is the playlist now shown (flags '$($copy[0].Flags)')" }
        Add-Own $follower $copy
        Assert-Rig (Wait-Synced $main $follower 20) 'and the mirror Rock is back to the leader''s three tracks, with that one copy and nothing else added'
        $rock = Find-Index $follower 'Rock' 'mirror'
        [void](Invoke-Driver $follower 'removeitems' @("$rock", '0', '1'))
        Assert-Rig (Wait-RigUntil { @((Get-Lists $follower) | Where-Object { $_.Name.StartsWith('Rock (local') }).Count -eq 2 } 15) 'a second edit makes a second local copy'
        $second = @((Get-Lists $follower) | Where-Object { $_.Name -ceq 'Rock (local 2)' })
        Assert-Rig ($second.Count -eq 1 -and $second[0].Flags -notmatch 'a') 'a copy of a mirror that was not being shown does not take over the view'
        Assert-Rig ($second.Count -eq 1 -and $second[0].Paths.Count -eq 2 -and -not $second[0].Mirror) "the second copy holds the mirror's three tracks less the one removed ($(if ($second.Count -eq 1) { $second[0].Paths.Count } else { 'no copy' }))"
        Add-Own $follower $second
        Assert-Rig (Wait-Synced $main $follower 20) 'the mirror is put back again, with the second copy and nothing else added'
        $copies = @((Get-Lists $follower) | Where-Object { $_.Name.StartsWith('Rock (local') } | ForEach-Object { $_.Name })
        Note ("{0}: local copies are named {1}" -f $pair, ($copies -join ', '))

        $jazz = Find-Index $follower 'Jazz' 'mirror'
        [void](Invoke-Driver $follower 'rename' @("$jazz", 'My Jazz'))
        Assert-Rig (Wait-RigUntil { (Test-List $follower 'My Jazz' 'own') -and (Test-List $follower 'Jazz' 'mirror') } 15) 'a renamed mirror: my name goes to a copy and the mirror is called Jazz again'
        $myJazz = @((Get-Lists $follower) | Where-Object { $_.Name -ceq 'My Jazz' -and -not $_.Mirror })
        Assert-Rig ($myJazz.Count -eq 1 -and $myJazz[0].Paths.Count -eq 4) "the copy under my name holds Jazz's four tracks ($(if ($myJazz.Count -eq 1) { $myJazz[0].Paths.Count } else { "$($myJazz.Count) copies" }))"
        Add-Own $follower $myJazz
        Assert-Rig (Wait-Synced $main $follower 20) 'mirrors equal the leader after the rename, with that copy and nothing else added'

        $keep = Find-Index $follower 'Keep 01' 'mirror'
        $before = (Get-Lists $follower).Count
        [void](Invoke-Driver $follower 'undobackup' @("$keep"))
        [void](Invoke-Driver $follower 'removeitems' @("$keep", '0', '1'))
        [void](Invoke-Driver $follower 'undo' @("$keep"))
        Start-Sleep -Seconds 5
        Assert-Rig ((Get-Lists $follower).Count -eq $before) 'an edit undone within a second and a half leaves no copy'

        [void](Invoke-Driver $follower 'remove' @("$(Find-Index $follower 'Keep 02' 'mirror')"))
        Add-Items $main (Find-Index $main 'Keep 02') @("file://D:\Music\Keep 2\later.flac")
        Start-Sleep -Seconds 7
        Assert-Rig ((Find-Lists $follower 'Keep 02').Count -eq 0) 'a mirror deleted on the follower stays gone when the leader changes it'
        Assert-Rig (Wait-RigUntil { (Get-Skipped $follower) -eq 1 } 10) 'it is on the not-mirrored list'
        Assert-Rig (Push-Answer $follower $idSkippedList 0 $idAgain) 'Mirror again for Keep 02'
        Assert-Rig (Wait-Synced $main $follower 20) 'it comes back with the leader''s current tracks'

        Assert-Rig (Open-UnisonPage $follower) 'the follower page opens'
        Assert-Rig ((Set-PageChecked $follower $idReturn $true) -and (Push-RigApply $follower)) 'deleted mirrors come back: switched on'
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
        Assert-Rig (Wait-Synced $main $follower 30) 'still in step after the setting changed'
        [void](Invoke-Driver $follower 'remove' @("$(Find-Index $follower 'Keep 03' 'mirror')"))
        Assert-Rig (Wait-RigUntil { (Find-Lists $follower 'Keep 03').Count -eq 1 } 30) 'with that setting a deleted mirror comes back by itself'
        Assert-Rig (Wait-Synced $main $follower 20) 'and holds the leader''s tracks'

        foreach ($n in 1..4) { [void](Invoke-Driver $main 'remove' @("$(Find-Index $main "Few $n")")) }
        Assert-Rig (Wait-Synced $main $follower 30) 'four playlists deleted on the leader are deleted on the follower without a question'

        foreach ($n in 1..6) { [void](Invoke-Driver $main 'remove' @("$(Find-Index $main "Del $n")")) }
        Start-Sleep -Seconds 9
        $held = @((Get-Lists $follower) | Where-Object { $_.Name -like 'Del ?' -and $_.Mirror })
        Assert-Rig ($held.Count -eq 6) "six deletions at once are held back ($($held.Count) of 6 still there)"
        $stillOpen = Wait-RigUntil { (Get-Clashes $follower) -ge 0 } 1
        if (-not $stillOpen) {
            Note "${pair}: the decisions window was not open any more, so it is opened again from the page (allowed: the question waits there)"
            Open-Decisions $follower
        }
        Assert-Rig (Wait-RigUntil { (Get-DeleteQuestion $follower) -like ($say.AskDeleteManyWhole -f 6) } 10) "the window asks: '$(Get-DeleteQuestion $follower)'"
        Save-RigWindowShot $follower $titleDecisions (Join-Path $Out "$pair-decisions-deletions.png")
        Assert-Rig (Push-WindowButton $follower $titleDecisions $idDeleteNo) 'Keep them pressed'
        Assert-Rig (Wait-RigUntil { @((Get-Lists $follower) | Where-Object { $_.Name -like 'Del ?' -and -not $_.Mirror }).Count -eq 6 } 15) 'the six stay, as ordinary playlists'
        $kept = @((Get-Lists $follower) | Where-Object { $_.Name -like 'Del ?' -and -not $_.Mirror })
        Assert-Rig (@($kept | Where-Object { $_.Paths.Count -eq 2 }).Count -eq 6) "each of the six kept its two tracks ($(@($kept | ForEach-Object { Get-RigListText $_ }) -join ', '))"
        Add-Own $follower $kept
        Assert-Rig (Wait-Synced $main $follower 20) 'the mirrors equal the leader, and besides them only the six kept playlists were added'

        foreach ($n in 1..6) { [void](Add-Playlist $main "Gone $n" (Tracks "Gone $n" (1..2))) }
        Assert-Rig (Wait-Synced $main $follower 30) 'six new playlists arrive'
        foreach ($n in 1..6) { [void](Invoke-Driver $main 'remove' @("$(Find-Index $main "Gone $n")")) }
        Assert-Rig (Wait-RigUntil { (Get-DeleteQuestion $follower) -like ($say.AskDeleteMany -f 6) } 20) 'the window asks about six deletions again'
        Assert-Rig (Push-WindowButton $follower $titleDecisions $idDeleteYes) 'Delete them pressed'
        Assert-Rig (Wait-RigUntil { @((Get-Lists $follower) | Where-Object { $_.Name -like 'Gone ?' }).Count -eq 0 } 15) 'the six are deleted'
        Assert-Rig (Wait-Synced $main $follower 20) 'the mirrors equal the leader'
        $mine = Find-Lists $follower 'Mine'
        Assert-Rig ($mine.Count -eq 1 -and $mine[0].Paths.Count -eq 2 -and -not $mine[0].Mirror) 'the follower''s own playlist was never touched'

        foreach ($letter in 'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H') { [void](Add-Playlist $follower "Bulk $letter" (Tracks "Bulk $letter mine" 1)) }
        $follower.Own = @((Get-Lists $follower) | Where-Object { -not $_.Mirror })
        foreach ($letter in 'A', 'B', 'C') { [void](Add-Playlist $main "Bulk $letter" (Tracks "Bulk $letter main" (1..3))) }
        Assert-Rig (Wait-RigUntil { (Get-Clashes $follower) -eq 3 } 20) 'three new clashes are listed'
        Assert-Rig (Push-AskingButton $follower $titleDecisions $idKeepAll) 'Keep all mine as local copies pressed'
        $asked = Read-Question $follower 'Yes'
        Assert-Rig ($asked -like ($say.AskKeep -f 3)) "Keep all mine as local copies asked first, answered Yes: '$asked'"
        Assert-Rig (Wait-RigUntil { @('A', 'B', 'C' | Where-Object { (Find-Lists $follower "Bulk $_ (local)").Count -eq 1 }).Count -eq 3 } 20) 'each of the three is kept as a local copy'
        foreach ($letter in 'A', 'B', 'C') { Rename-Own $follower "Bulk $letter" "Bulk $letter (local)" }
        Assert-Rig (Wait-Synced $main $follower 20) 'the three mirrors took the plain names, and nothing else was added'
        Assert-Rig ((Get-Clashes $follower) -eq 0) 'no clash is left'

        foreach ($letter in 'D', 'E', 'F') { [void](Add-Playlist $main "Bulk $letter" (Tracks "Bulk $letter main" (1..3))) }
        Assert-Rig (Wait-RigUntil { (Get-Clashes $follower) -eq 3 } 20) 'three more clashes are listed'
        Assert-Rig (Push-AskingButton $follower $titleDecisions $idSkipAll) 'Mirror none of them pressed'
        $asked = Read-Question $follower 'Yes'
        Assert-Rig ($asked -like ($say.AskSkip -f 3)) "Mirror none of them asked first, answered Yes: '$asked'"
        Assert-Rig (Wait-RigUntil { (Get-Clashes $follower) -eq 0 -and (Get-Skipped $follower) -eq 3 } 10) 'no clash left; the three are on the not-mirrored list'
        Assert-Rig (Wait-Synced $main $follower 20 @('Bulk D', 'Bulk E', 'Bulk F')) 'my three playlists are untouched and none of them was mirrored'

        foreach ($letter in 'G', 'H') { [void](Add-Playlist $main "Bulk $letter" (Tracks "Bulk $letter main" (1..3))) }
        Assert-Rig (Wait-RigUntil { (Get-Clashes $follower) -eq 2 } 20) 'two more clashes are listed'
        Assert-Rig (Push-AskingButton $follower $titleDecisions $idReplaceAll) 'Replace all mine pressed'
        $asked = Read-Question $follower 'Yes' 10
        Assert-Rig ($asked -like ($say.AskReplace -f 2)) "it asked first, answered Yes: '$asked'"
        Remove-Own $follower 'Bulk G'
        Remove-Own $follower 'Bulk H'
        Assert-Rig (Wait-Synced $main $follower 30 @('Bulk D', 'Bulk E', 'Bulk F')) 'my two playlists became the mirrors, with no copy of them left'
        Assert-Rig ((Get-Clashes $follower) -eq 0) 'no clash is left'

        Assert-Rig (Close-Decisions $follower) 'the decisions window closes'
        Close-Rigs @($follower, $main) -Within 5000
    } finally {
        Stop-RigHard $main
        Stop-RigHard $follower
    }
}

try {
    $pairs = @(@('1.6.20', '1.6.20', '1.6.20'), @('2.26.3-x64', '2.26.3-x64', '2.26.3-x64'), @('1.6.20-main-2.26.3-x86-follower', '1.6.20', '2.26.3-x86'))
    $port = 47951
    foreach ($pair in $pairs) {
        if ($Only -and $pair[0] -notlike "*$Only*") { continue }
        try {
            Test-Pair $pair[0] $pair[1] $pair[2] $port
        } catch {
            Assert-Rig $false "$($pair[0]) stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
            Save-RigScreenshot (Join-Path $Out "decide-$($pair[0])-stopped.png")
            Stop-Leftovers
        }
        $port += 10
    }
} catch {
    Assert-Rig $false "scenario stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
} finally {
    Complete-RigRun $Out
}

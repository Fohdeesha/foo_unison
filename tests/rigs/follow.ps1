#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [string]$Only = ''
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

function Get-Shared($rig) {
    return ,@((Get-Lists $rig) | Where-Object { $_.Flags -notmatch 'u' -and $ignored -notcontains $_.Name.ToLowerInvariant() })
}

function Get-Difference($expected, $follower) {
    return (Get-RigFollowerDifference -Shared $expected -Own $follower.Own -Lists (Get-Lists $follower) -InOrder -OwnMayBeAdopted:([bool]$follower.Adopting))
}

function Wait-Synced($main, $follower, [double]$seconds) {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $expected = Get-Shared $main
    $difference = 'not compared'
    while ($watch.Elapsed.TotalSeconds -lt $seconds) {
        $difference = Get-Difference $expected $follower
        if ($difference -eq '') { return [pscustomobject]@{ Ok = $true; Seconds = [math]::Round($watch.Elapsed.TotalSeconds, 1); Difference = ''; Count = $expected.Count } }
        Start-Sleep -Milliseconds 300
    }
    return [pscustomobject]@{ Ok = $false; Seconds = [math]::Round($watch.Elapsed.TotalSeconds, 1); Difference = $difference; Count = $expected.Count }
}

function Assert-Synced($main, $followers, [double]$seconds, [string]$what) {
    foreach ($follower in $followers) {
        $result = Wait-Synced $main $follower $seconds
        Assert-Rig $result.Ok "${what}: $($follower.Name) mirrors the leader's $($result.Count) playlists in the leader's tab order, none twice, beside exactly its own playlists, after $($result.Seconds) s$(if ($result.Difference) { ' - ' + $result.Difference })"
    }
}

function Add-MainPlaylists($rig, [int]$extraPlaylists, [int]$extraEntries) {
    Add-SampleSet $rig
    $each = [int][math]::Floor($extraEntries / [math]::Max(1, $extraPlaylists))
    for ($p = 0; $p -lt $extraPlaylists; $p++) {
        $paths = for ($i = 0; $i -lt $each; $i++) { 'file://D:\Music\Collection {0:D3}\Disc {1}\{2:D3} Song {3:D6}.mp3' -f $p, ($i % 4 + 1), ($i + 1), ($p * 1000 + $i) }
        [void](Add-Playlist $rig ('Collection {0:D3}' -f $p) $paths)
    }
}

function Test-Set($set, [int]$port) {
    Write-Rig "---- $($set.name)"
    $main = New-Instance "follow-$($set.name)-main-$($set.main)" $set.main
    $followers = @(foreach ($build in $builds.Keys) { New-Instance "follow-$($set.name)-$build" $build })
    $all = @($main) + $followers
    try {
        Add-MainPlaylists $main $set.extraPlaylists $set.extraEntries
        foreach ($follower in $followers) {
            [void](Add-Playlist $follower 'Selection' @('file://D:\Music\Follower\own selection.flac'))
            [void](Add-Playlist $follower 'Mine' @('file://D:\Music\Follower\mine 1.flac', 'file://D:\Music\Follower\mine 2.flac'))
        }
        Set-Leader $main $port "Main $($set.name)"

        $shared = (Get-Shared $main).Count
        $entries = 0
        foreach ($list in (Get-Shared $main)) { $entries += $list.Paths.Count }
        Note "$($set.name): the leader shares $shared playlists with $entries entries"

        foreach ($follower in $followers) {
            $follower.Own = Get-Lists $follower
            $follower.Adopting = $true
            $started = Get-Date
            Set-Follower $follower $port -Name "Follower $($follower.Name)" -Quick -KeepPage
            $result = Wait-Synced $main $follower 120
            $took = [math]::Round(((Get-Date) - $started).TotalSeconds, 1)
            Assert-Rig $result.Ok "first sync: $($follower.Name) holds the leader's $shared playlists and $entries entries in the leader's tab order, none twice, and of its own playlists only those taken over are gone, $took s after Apply$(if ($result.Difference) { ' - ' + $result.Difference })"
            $status = Get-Status $follower
            Assert-Rig ($status -like ($say.Mirrored -f $shared)) "$($follower.Name): the page says so: '$status'"
            Save-RigWindowShot $follower $titlePage (Join-Path $Out "$($follower.Name)-page-follower.png")
            Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
            $own = Find-Lists $follower 'Selection' 'own'
            Assert-Rig ($own.Count -eq 1 -and $own[0].Paths.Count -eq 1 -and $own[0].Paths[0] -like '*own selection.flac') "$($follower.Name): its own Selection playlist is untouched and the leader's was not mirrored"
            $mine = Find-Lists $follower 'Mine' 'own'
            Assert-Rig ($mine.Count -eq 1 -and $mine[0].Paths.Count -eq 2) "$($follower.Name): its own playlist 'Mine' is untouched"
            Assert-Rig (-not (Test-List $follower 'Smart')) "$($follower.Name): the leader's autoplaylist was not mirrored"
            $follower.Own = @((Get-Lists $follower) | Where-Object { -not $_.Mirror })
            $follower.Adopting = $false
            Note "$($follower.Name): its own playlists after the first sync: $(@($follower.Own | ForEach-Object { Get-RigListText $_ }) -join ', ')"
        }
        Assert-Rig (Open-UnisonPage $main) 'the main page opens again'
        $status = Get-Status $main
        Assert-Rig ($status -like ($say.Followers -f $followers.Count)) "the leader counts $($followers.Count) followers: '$status'"
        Assert-Rig (Close-UnisonPage $main) "$($main.Name): the page closes"

        $rock = Find-Index $main 'Rock'
        $editAt = Get-Date
        Add-Items $main $rock @("file://D:\Music\Rock\04.flac")
        Assert-Synced $main $followers 15 'append'
        Note "$($set.name): an appended track was on every follower $([math]::Round(((Get-Date) - $editAt).TotalSeconds, 1)) s after the edit"
        [void](Invoke-Driver $main 'removeitems' @("$rock", '0', '2'))
        Assert-Synced $main $followers 15 'remove tracks'
        $big = Find-Index $main 'Big'
        foreach ($follower in $followers) { [void](Invoke-Driver $follower 'stall' @('start')) }
        [void](Invoke-Driver $main 'stall' @('start'))
        [void](Invoke-Driver $main 'reverse' @("$big") 60)
        Start-Sleep -Seconds 12
        $pauses = @($followers | ForEach-Object { "$($_.Name) $(((Invoke-Driver $_ 'stall' @('stop'))[0] -split "`t")[1]) ms" })
        $mainPause = ((Invoke-Driver $main 'stall' @('stop'))[0] -split "`t")[1]
        Note "$($set.name): longest pause of the main thread while 20,000 tracks were reordered and mirrored: leader $mainPause ms (includes the reorder itself); followers $($pauses -join ', ')"
        Assert-Synced $main $followers 30 'reorder 20,000 tracks'
        [void](Invoke-Driver $main 'sort' @("$big", '%path%') 60)
        Assert-Synced $main $followers 30 'sort 20,000 tracks'
        [void](Invoke-Driver $main 'moveitem' @("$big", '19999', '0') 60)
        Assert-Synced $main $followers 30 'move one track of 20,000'
        [void](Invoke-Driver $main 'rename' @("$(Find-Index $main 'Twin')", 'Twin renamed'))
        Assert-Synced $main $followers 15 'rename'
        [void](Add-Playlist $main 'Late' @('file://D:\Music\Late\1.flac', 'file://D:\Music\Late\2.flac'))
        [void](Add-Playlist $main ('N' + [char]0x00E4 + 'chste ' + [char]0x65E5 + [char]0x672C) @(('file://D:\Music\' + [char]0x65E5 + [char]0x672C + '\' + [char]0x97F3 + '.flac')))
        Assert-Synced $main $followers 15 'create'
        [void](Invoke-Driver $main 'remove' @("$(Find-Index $main 'Empty')"))
        Assert-Synced $main $followers 15 'delete'
        [void](Invoke-Driver $main 'clear' @("$(Find-Index $main 'Late')"))
        Assert-Synced $main $followers 15 'empty a playlist'
        foreach ($follower in $followers) {
            $own = Find-Lists $follower 'Selection' 'own'
            $mine = Find-Lists $follower 'Mine' 'own'
            Assert-Rig ($own.Count -eq 1 -and $own[0].Paths.Count -eq 1 -and $mine.Count -eq 1 -and $mine[0].Paths.Count -eq 2) "$($follower.Name): its own playlists are still untouched after the edits"
        }

        $away = $followers[0]
        $stopped = Stop-Rig $away
        Assert-Rig $stopped.Clean "$($away.Name) closes cleanly while connected ($($stopped.Milliseconds) ms, exit code $($stopped.ExitCode))"
        Add-Items $main (Find-Index $main 'Rock') @("file://D:\Music\Rock\while away.flac")
        [void](Add-Playlist $main 'Made while away' @('file://D:\Music\Away\1.flac'))
        [void](Invoke-Driver $main 'remove' @("$(Find-Index $main 'Late')"))
        Assert-Rig ((Start-Rig $away) -ge 0) "$($away.Name) started again"
        Assert-Synced $main @($away) 30 'a follower that was off catches up'

        $stopped = Stop-Rig $main
        Assert-Rig $stopped.Clean "the leader closes cleanly with $($followers.Count) followers connected ($($stopped.Milliseconds) ms, exit code $($stopped.ExitCode))"
        Start-Sleep -Seconds 3
        foreach ($follower in $followers) { Assert-Rig (-not $follower.Process.HasExited) "$($follower.Name) keeps running without its leader" }
        Assert-Rig ((Start-Rig $main) -ge 0) 'the leader started again'
        $movedPort = $port + 50
        Set-Leader $main $movedPort "Main $($set.name)"
        [void](Add-Playlist $main 'After the restart' @('file://D:\Music\After\1.flac'))
        Assert-Synced $main $followers 75 "followers find the restarted leader on its new port $movedPort by themselves, through the search, although they were set up with 127.0.0.1:$port"

        Stop-RigHard $main
        Start-Sleep -Seconds 2
        Assert-Rig ((Start-Rig $main) -ge 0) 'the leader started after being killed'
        [void](Add-Playlist $main 'After the kill' @('file://D:\Music\After\2.flac'))
        Assert-Synced $main $followers 75 'followers follow the leader again after it was killed'
        $expected = Get-Shared $main
        foreach ($follower in $followers) {
            $difference = Get-Difference $expected $follower
            Assert-Rig ($difference -eq '') "$($follower.Name): after the leader lost unsaved state no playlist exists twice (both Twins counted as the leader has them) and no playlist of its own appeared or went missing$(if ($difference) { ' - ' + $difference })"
        }

        Set-Leader $main $movedPort "Main $($set.name)" 'open sesame'
        [void](Add-Playlist $main 'Behind the key' @('file://D:\Music\Key\1.flac'))
        Start-Sleep -Seconds 6
        $locked = $followers[0]
        Assert-Rig (Open-UnisonPage $locked) "$($locked.Name): the page opens"
        Assert-Rig (Wait-Status $locked $say.KeyRefused 45) "$($locked.Name): without the key the page says why it is not connected: '$(Get-Status $locked)'"
        Assert-Rig (-not (Test-List $locked 'Behind the key')) "$($locked.Name): nothing new arrives without the key"
        Assert-Rig ((Set-PageText $locked $idKey 'open sesame') -and (Push-RigApply $locked)) "$($locked.Name): the key entered"
        Assert-Synced $main @($locked) 45 'with the right key the follower catches up'
        Assert-Rig (Close-UnisonPage $locked) "$($locked.Name): the page closes"

        Close-Rigs $all -Within 5000
    } finally {
        foreach ($rig in $all) { Stop-RigHard $rig }
    }
}

$sets = @(
    @{ name = 'a'; main = '1.6.20'; extraPlaylists = 104; extraEntries = 30000 },
    @{ name = 'b'; main = '2.26.3-x64'; extraPlaylists = 10; extraEntries = 2000 },
    @{ name = 'c'; main = '2.26.3-x86'; extraPlaylists = 10; extraEntries = 2000 }
)

try {
    $port = 47901
    foreach ($set in $sets) {
        if ($Only -and $set.name -ne $Only) { continue }
        try {
            Test-Set $set $port
        } catch {
            Assert-Rig $false "set $($set.name) stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
            Save-RigScreenshot (Join-Path $Out "follow-$($set.name)-stopped.png")
            Stop-Leftovers
        }
        $port++
    }
} catch {
    Assert-Rig $false "scenario stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
} finally {
    Complete-RigRun $Out
}

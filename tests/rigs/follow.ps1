#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [string]$Only = ''
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$idRole = 1101
$idName = 1102
$idPort = 1103
$idKey = 1104
$idStatus = 1106
$idMain = 1109
$idSearch = 1110
$idAddress = 1112
$idSyncNow = 1115
$mirrorProperty = '9B526E5C-C5B7-4FE6-B2E7-C4DDFC882998'
$ignored = @('selection', 'library viewer selection')
$cache = Join-Path $root 'cache'
$bin = Join-Path $root 'build\bin'

function Note($text) { Write-Rig "note: $text" }

function New-TestRig($definition) {
    $rig = New-Rig -Root (Join-Path $root 'rigs') -Name $definition.name -Installer (Join-Path $cache $definition.installer) -Platform $definition.platform
    Add-RigComponent $rig (Join-Path $bin "$($definition.platform)\foo_unison_testdriver.dll")
    Add-RigComponent $rig (Join-Path $bin "$($definition.platform)\foo_unison.dll")
    Assert-Rig ((Start-Rig $rig) -ge 0) "$($definition.name) started"
    Assert-Rig (Close-RigFirstRunDialog $rig) "$($definition.name): closed the first-run appearance dialog"
    return $rig
}

function Set-Main($rig, [string]$name, [int]$port, [string]$key) {
    Assert-Rig (Open-UnisonPage $rig) "$($rig.Name): the Unison page opens"
    $done = (Set-PageChoice $rig $idRole 1)
    $done = (Set-PageText $rig $idName $name) -and $done
    $done = (Set-PageText $rig $idPort "$port") -and $done
    $done = (Set-PageText $rig $idKey $key) -and $done
    Assert-Rig $done "$($rig.Name): main role, port $port, key '$key' entered"
    Assert-Rig (Push-RigApply $rig) "$($rig.Name): Apply pressed"
}

function Set-Follower($rig, [string]$name, [string]$address, [string]$key) {
    Assert-Rig (Open-UnisonPage $rig) "$($rig.Name): the Unison page opens"
    $done = (Set-PageChoice $rig $idRole 2)
    $done = (Set-PageText $rig $idName $name) -and $done
    $done = (Set-PageText $rig $idKey $key) -and $done
    $done = (Set-PageChoice $rig $idMain 0) -and $done
    $done = (Set-PageText $rig $idAddress $address) -and $done
    Assert-Rig $done "$($rig.Name): follower role, address '$address', key '$key' entered"
    Assert-Rig (Push-RigApply $rig) "$($rig.Name): Apply pressed"
}

function Get-Status($rig) {
    return (Get-PageText $rig $idStatus)
}

function Read-Lists([string[]]$lines) {
    $lists = New-Object System.Collections.Generic.List[object]
    $current = $null
    foreach ($line in $lines) {
        if ($line.StartsWith("P`t")) {
            $parts = $line -split "`t"
            $current = [pscustomobject]@{ Name = $parts[2]; Flags = $parts[4]; Mirror = $false; Entries = New-Object System.Collections.Generic.List[string] }
            $lists.Add($current)
        } elseif ($line.StartsWith("X`t") -and $current) {
            $current.Mirror = $true
        } elseif ($line.StartsWith("E`t") -and $current) {
            $current.Entries.Add($line)
        }
    }
    return ,$lists.ToArray()
}

function Get-Lists($rig) {
    return ,(Read-Lists (Invoke-Driver $rig 'dump' @($mirrorProperty) 120))
}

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

function Add-Playlist($rig, [string]$name, [string[]]$paths) {
    $index = (Invoke-Driver $rig 'create' @($name))[0]
    if ($paths.Count -gt 0) {
        $entries = $paths | ForEach-Object { "0`t$_" }
        [void](Invoke-Driver $rig 'additems' (@($index, 'end') + $entries))
    }
    return $index
}

function Find-Index($rig, [string]$name) {
    foreach ($line in (Invoke-Driver $rig 'list')) {
        $parts = $line -split "`t"
        if ($parts[0] -eq 'P' -and $parts[2] -ceq $name) { return [int]$parts[1] }
    }
    return -1
}

function Get-Local($rig, [string]$name) {
    return ,@((Get-Lists $rig) | Where-Object { $_.Name -ceq $name -and -not $_.Mirror })
}

function Add-MainPlaylists($rig, [int]$extraPlaylists, [int]$extraEntries) {
    $bigList = Join-Path $Out "$($rig.Name)-big.txt"
    $paths = for ($i = 0; $i -lt 20000; $i++) { 'file://D:\Music\Artist {0:D3}\Album {1:D2}\{2:D2} - Track {3:D5}.flac' -f ($i % 300), ($i % 23), ($i % 17 + 1), $i }
    [IO.File]::WriteAllLines($bigList, $paths, (New-Object Text.UTF8Encoding $false))
    [void](Add-Playlist $rig 'Rock' @('file://D:\Music\Rock\01.flac', 'file://D:\Music\Rock\02.flac', 'file://D:\Music\Rock\03.flac'))
    [void](Add-Playlist $rig ("T" + [char]0x00EB + "st " + [char]0x6D4B + [char]0x8BD5) @(("file://D:\Music\" + [char]0x00FC + "ml\" + [char]0x6D4B + ".flac"), 'file://\\server\share\x.mp3'))
    [void](Add-Playlist $rig 'Empty' @())
    [void](Add-Playlist $rig 'Twin' @('file://D:\Music\Twin\a.flac'))
    [void](Add-Playlist $rig 'Twin' @('file://D:\Music\Twin\b.flac', 'file://D:\Music\Twin\c.flac'))
    [void](Add-Playlist $rig 'Selection' @('file://D:\Music\Rock\01.flac'))
    $smart = Add-Playlist $rig 'Smart' @()
    [void](Invoke-Driver $rig 'autoplaylist' @($smart, 'artist HAS a'))
    $big = (Invoke-Driver $rig 'create' @('Big'))[0]
    [void](Invoke-Driver $rig 'additemsfile' @($big, 'end', $bigList) 60)
    $each = [int][math]::Floor($extraEntries / [math]::Max(1, $extraPlaylists))
    for ($p = 0; $p -lt $extraPlaylists; $p++) {
        $file = Join-Path $Out "$($rig.Name)-list.txt"
        $lines = for ($i = 0; $i -lt $each; $i++) { 'file://D:\Music\Collection {0:D3}\Disc {1}\{2:D3} Song {3:D6}.mp3' -f $p, ($i % 4 + 1), ($i + 1), ($p * 1000 + $i) }
        [IO.File]::WriteAllLines($file, [string[]]$lines, (New-Object Text.UTF8Encoding $false))
        $index = (Invoke-Driver $rig 'create' @(('Collection {0:D3}' -f $p)))[0]
        [void](Invoke-Driver $rig 'additemsfile' @($index, 'end', $file) 60)
    }
}

function Test-Set($set, [int]$port) {
    Write-Rig "---- $($set.name)"
    $main = New-TestRig $set.main
    $followers = @($set.followers | ForEach-Object { New-TestRig $_ })
    $all = @($main) + $followers
    try {
        Add-MainPlaylists $main $set.extraPlaylists $set.extraEntries
        foreach ($follower in $followers) {
            [void](Add-Playlist $follower 'Selection' @('file://D:\Music\Follower\own selection.flac'))
            [void](Add-Playlist $follower 'Mine' @('file://D:\Music\Follower\mine 1.flac', 'file://D:\Music\Follower\mine 2.flac'))
        }
        Set-Main $main "Main $($set.name)" $port ''
        Assert-Rig (Wait-RigUntil { (Get-Status $main) -like "Listening on port $port.*" } 30) "the leader is listening: '$(Get-Status $main)'"
        Assert-Rig (Close-UnisonPage $main) "$($main.Name): the page closes"

        $shared = (Get-Shared $main).Count
        $entries = 0
        foreach ($list in (Get-Shared $main)) { $entries += $list.Entries.Count }
        Note "$($set.name): the leader shares $shared playlists with $entries entries"

        foreach ($follower in $followers) {
            $follower | Add-Member -NotePropertyName Own -NotePropertyValue (Get-Lists $follower) -Force
            $follower | Add-Member -NotePropertyName Adopting -NotePropertyValue $true -Force
            $started = Get-Date
            Set-Follower $follower "Follower $($follower.Name)" "127.0.0.1:$port" ''
            $result = Wait-Synced $main $follower 120
            $took = [math]::Round(((Get-Date) - $started).TotalSeconds, 1)
            Assert-Rig $result.Ok "first sync: $($follower.Name) holds the leader's $shared playlists and $entries entries in the leader's tab order, none twice, and of its own playlists only those taken over are gone, $took s after Apply$(if ($result.Difference) { ' - ' + $result.Difference })"
            $status = Get-Status $follower
            Assert-Rig ($status -like "Connected to `"Main $($set.name)`".*Playlists mirrored: $shared.*") "$($follower.Name): the page says so: '$status'"
            Save-RigWindowShot $follower 'Preferences' (Join-Path $Out "$($follower.Name)-page-follower.png")
            Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
            $own = Get-Local $follower 'Selection'
            Assert-Rig ($own.Count -eq 1 -and $own[0].Entries.Count -eq 1 -and $own[0].Entries[0] -like '*own selection.flac') "$($follower.Name): its own Selection playlist is untouched and the leader's was not mirrored"
            $mine = Get-Local $follower 'Mine'
            Assert-Rig ($mine.Count -eq 1 -and $mine[0].Entries.Count -eq 2) "$($follower.Name): its own playlist 'Mine' is untouched"
            Assert-Rig (@((Get-Lists $follower) | Where-Object { $_.Name -eq 'Smart' }).Count -eq 0) "$($follower.Name): the leader's autoplaylist was not mirrored"
            $follower.Own = @((Get-Lists $follower) | Where-Object { -not $_.Mirror })
            $follower.Adopting = $false
            Note "$($follower.Name): its own playlists after the first sync: $(@($follower.Own | ForEach-Object { Get-RigListText $_ }) -join ', ')"
        }
        Assert-Rig (Open-UnisonPage $main) 'the main page opens again'
        $status = Get-Status $main
        Assert-Rig ($status -like "*Followers connected: $($followers.Count)*") "the leader counts $($followers.Count) followers: '$status'"
        Assert-Rig (Close-UnisonPage $main) "$($main.Name): the page closes"

        $rock = Find-Index $main 'Rock'
        $editAt = Get-Date
        [void](Invoke-Driver $main 'additems' @("$rock", 'end', "0`tfile://D:\Music\Rock\04.flac"))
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
            $own = Get-Local $follower 'Selection'
            $mine = Get-Local $follower 'Mine'
            Assert-Rig ($own.Count -eq 1 -and $own[0].Entries.Count -eq 1 -and $mine.Count -eq 1 -and $mine[0].Entries.Count -eq 2) "$($follower.Name): its own playlists are still untouched after the edits"
        }

        $away = $followers[0]
        $stopped = Stop-Rig $away
        Assert-Rig $stopped.Clean "$($away.Name) closes cleanly while connected ($($stopped.Milliseconds) ms, exit code $($stopped.ExitCode))"
        [void](Invoke-Driver $main 'additems' @("$(Find-Index $main 'Rock')", 'end', "0`tfile://D:\Music\Rock\while away.flac"))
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
        Set-Main $main "Main $($set.name)" $movedPort ''
        Assert-Rig (Wait-RigUntil { (Get-Status $main) -like "Listening on port $movedPort.*" } 30) "the restarted leader listens on another port, ${movedPort}: '$(Get-Status $main)'"
        Assert-Rig (Close-UnisonPage $main) "$($main.Name): the page closes"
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

        Set-Main $main "Main $($set.name)" $movedPort 'open sesame'
        Assert-Rig (Close-UnisonPage $main) "$($main.Name): the page closes"
        [void](Add-Playlist $main 'Behind the key' @('file://D:\Music\Key\1.flac'))
        Start-Sleep -Seconds 6
        $locked = $followers[0]
        Assert-Rig (Open-UnisonPage $locked) "$($locked.Name): the page opens"
        Assert-Rig (Wait-RigUntil { (Get-Status $locked) -like '*refused the network key*' } 45) "$($locked.Name): without the key the page says why it is not connected: '$(Get-Status $locked)'"
        Assert-Rig (@((Get-Lists $locked) | Where-Object { $_.Name -eq 'Behind the key' }).Count -eq 0) "$($locked.Name): nothing new arrives without the key"
        Assert-Rig ((Set-PageText $locked $idKey 'open sesame') -and (Push-RigApply $locked)) "$($locked.Name): the key entered"
        Assert-Synced $main @($locked) 45 'with the right key the follower catches up'
        Assert-Rig (Close-UnisonPage $locked) "$($locked.Name): the page closes"

        foreach ($rig in $all) {
            if ($rig.Process.HasExited) { continue }
            $stopped = Stop-Rig $rig
            Assert-Rig ($stopped.Clean -and $stopped.Milliseconds -lt 5000) "$($rig.Name) closes cleanly ($($stopped.Milliseconds) ms, exit code $($stopped.ExitCode))"
            Assert-Rig ((Get-RigCrashReports $rig).Count -eq 0) "$($rig.Name): no crash report"
        }
    } finally {
        foreach ($rig in $all) { Stop-RigHard $rig }
    }
}

$sets = @(
    @{
        name = 'a'
        extraPlaylists = 104
        extraEntries = 30000
        main = @{ name = 'follow-a-main-1.6.20'; installer = 'foobar2000_v1.6.20.exe'; platform = 'Win32' }
        followers = @(
            @{ name = 'follow-a-f1-1.6.20'; installer = 'foobar2000_v1.6.20.exe'; platform = 'Win32' },
            @{ name = 'follow-a-f2-2.26.3-x86'; installer = 'foobar2000_v2.26.3.exe'; platform = 'Win32' },
            @{ name = 'follow-a-f3-2.26.3-x64'; installer = 'foobar2000-x64_v2.26.3.exe'; platform = 'x64' }
        )
    },
    @{
        name = 'b'
        extraPlaylists = 10
        extraEntries = 2000
        main = @{ name = 'follow-b-main-2.26.3-x64'; installer = 'foobar2000-x64_v2.26.3.exe'; platform = 'x64' }
        followers = @(
            @{ name = 'follow-b-f1-1.6.20'; installer = 'foobar2000_v1.6.20.exe'; platform = 'Win32' },
            @{ name = 'follow-b-f2-2.26.3-x86'; installer = 'foobar2000_v2.26.3.exe'; platform = 'Win32' },
            @{ name = 'follow-b-f3-2.26.3-x64'; installer = 'foobar2000-x64_v2.26.3.exe'; platform = 'x64' }
        )
    },
    @{
        name = 'c'
        extraPlaylists = 10
        extraEntries = 2000
        main = @{ name = 'follow-c-main-2.26.3-x86'; installer = 'foobar2000_v2.26.3.exe'; platform = 'Win32' }
        followers = @(
            @{ name = 'follow-c-f1-1.6.20'; installer = 'foobar2000_v1.6.20.exe'; platform = 'Win32' },
            @{ name = 'follow-c-f2-2.26.3-x86'; installer = 'foobar2000_v2.26.3.exe'; platform = 'Win32' },
            @{ name = 'follow-c-f3-2.26.3-x64'; installer = 'foobar2000-x64_v2.26.3.exe'; platform = 'x64' }
        )
    }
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
            Get-Process foobar2000 -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith((Join-Path $root 'rigs')) } | Stop-Process -Force
        }
        $port++
    }
} catch {
    Assert-Rig $false "scenario stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
} finally {
    Complete-RigRun $Out
}

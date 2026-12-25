#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [int]$ChaosSeconds = 90
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$sets = Join-Path $cache 'components'
$music = Join-Path $root 'music'
$port = 48093
$albums = @('Album A', 'Album B', 'Album C', 'Album D')

function New-Music {
    if (Test-Path $music) { Remove-Item $music -Recurse -Force }
    $made = @{}
    $tone = 220
    foreach ($album in $albums) {
        $folder = Join-Path $music $album
        New-Item -ItemType Directory -Force $folder | Out-Null
        $files = New-Object System.Collections.Generic.List[string]
        for ($n = 1; $n -le 10; $n++) {
            $path = Join-Path $folder ('{0:D2} Track.wav' -f $n)
            New-Wav $path 30 $tone
            $tone += 15
            $files.Add($path)
        }
        $made[$album] = $files.ToArray()
    }
    $folder = Join-Path $music 'Cue Album'
    New-Item -ItemType Directory -Force $folder | Out-Null
    New-Wav (Join-Path $folder 'album.wav') 60 330
    $cue = @(
        'PERFORMER "Rig Band"',
        'TITLE "Cue Album"',
        'FILE "album.wav" WAVE',
        '  TRACK 01 AUDIO',
        '    TITLE "First Song"',
        '    INDEX 01 00:00:00',
        '  TRACK 02 AUDIO',
        '    TITLE "Second Song"',
        '    INDEX 01 00:20:00',
        '  TRACK 03 AUDIO',
        '    TITLE "Third Song"',
        '    INDEX 01 00:40:00'
    )
    [IO.File]::WriteAllLines((Join-Path $folder 'album.cue'), [string[]]$cue, (New-Object Text.UTF8Encoding $false))
    $made['Cue Album'] = @((Join-Path $folder 'album.cue'))
    return $made
}

function Get-Titles($rig, [string]$name) {
    $list = Get-List $rig $name
    if (-not $list) { return '' }
    return (@((Invoke-Driver $rig 'titles' @("$($list.Index)", '%title%')) | Where-Object { $_.StartsWith("T`t") } | ForEach-Object { $_.Substring(2) }) -join '|')
}

function New-Loaded([string]$name, [string]$build, [string]$set, [string[]]$skip, [int]$beefweb, [bool]$httpTemplates) {
    $rig = New-Rig $name $build
    Add-Unison $rig
    $userFolder = Join-Path $rig.Profile $(if ($rig.Platform -eq 'x64') { 'user-components-x64' } else { 'user-components' })
    New-Item -ItemType Directory -Force $userFolder | Out-Null
    $loaded = @(Get-ChildItem (Join-Path $sets $set) -Directory | Where-Object { $skip -notcontains $_.Name })
    foreach ($component in $loaded) { Copy-Item $component.FullName $userFolder -Recurse -Force }
    if ($httpTemplates) { Copy-Item (Join-Path $sets 'profile-1.6\foo_httpcontrol_data') $rig.Profile -Recurse -Force }
    $config = Join-Path $rig.Dir 'beefweb.json'
    $settings = [ordered]@{ port = $beefweb; allowRemote = $false; musicDirs = @($music) }
    [IO.File]::WriteAllText($config, ($settings | ConvertTo-Json -Compress), (New-Object Text.UTF8Encoding $false))
    $rig | Add-Member -NotePropertyName BeefwebPort -NotePropertyValue $beefweb
    $rig | Add-Member -NotePropertyName BeefwebConfig -NotePropertyValue $config
    $rig | Add-Member -NotePropertyName Loaded -NotePropertyValue @($loaded | ForEach-Object { $_.Name })
    return $rig
}

function Start-Instance($rig) {
    $env:BEEFWEB_CONFIG_FILE = $rig.BeefwebConfig
    $started = Start-Rig $rig 90
    Assert-Rig ($started -ge 0) "$($rig.Name) started ($started ms)"
    if ($started -ge 0) { [void](Close-RigFirstRunDialog $rig) }
    return ($started -ge 0)
}

function Invoke-Beefweb($rig, [string]$method, [string]$path, $body = $null) {
    $uri = "http://127.0.0.1:$($rig.BeefwebPort)/$path"
    if ($null -ne $body) {
        $json = ConvertTo-Json -InputObject $body -Depth 6 -Compress
        return Invoke-RestMethod -Method $method -Uri $uri -Body ([Text.Encoding]::UTF8.GetBytes($json)) -ContentType 'application/json' -TimeoutSec 20
    }
    return Invoke-RestMethod -Method $method -Uri $uri -TimeoutSec 20
}

function Get-BeefwebLists($rig) {
    return ,@((Invoke-Beefweb $rig 'Get' 'api/playlists').playlists)
}

function Get-BeefwebId($rig, [string]$title) {
    $found = @((Get-BeefwebLists $rig) | Where-Object { $_.title -ceq $title })
    if ($found.Count -eq 0) { throw "beefweb on $($rig.Name) has no playlist '$title'" }
    return $found[0].id
}

function Invoke-Http([string]$query) {
    $answer = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:8888/?$query" -TimeoutSec 20
    return $answer.StatusCode
}

function Get-NameOnly($lists, [string[]]$skip) {
    return ,@($lists | ForEach-Object { if ($skip -ccontains $_.Name) { [pscustomobject]@{ Name = $_.Name; Mirror = $_.Mirror; Entries = @(); Paths = @() } } else { $_ } })
}

function Get-Differences($leader, $follower, [string[]]$skip) {
    $shared = Get-NameOnly @((Get-Lists $leader) | Where-Object { $ignored -notcontains $_.Name.ToLowerInvariant() }) $skip
    $lists = Get-NameOnly (Get-Lists $follower) $skip
    return (Get-RigFollowerDifference -Shared $shared -Own $follower.Own -Lists $lists -OwnMayBeAdopted)
}

function Assert-InStep($leader, $followers, [string]$what, [string[]]$skip = @(), [double]$timeout = 30) {
    foreach ($follower in $followers) {
        $script:problems = 'not compared'
        $same = Wait-RigUntil { $script:problems = Get-Differences $leader $follower $skip; $script:problems -eq '' } $timeout
        Assert-Rig $same "$($follower.Name) in step with the leader after ${what}: every playlist it shares mirrored once, and besides them exactly the follower's own playlists$(if (-not $same) { ' - ' + $script:problems })"
    }
}

try {
    Write-Rig '---- music: 4 albums of 10 thirty-second WAV files'
    $files = New-Music
    Note "music in $music"

    Write-Rig '---- three foobar2000 installs with the components of Jon''s PCs'
    $leader = New-Loaded 'interop-leader-1.6.20' '1.6.20' 'fb1.6' @() 8890 $true
    $one = New-Loaded 'interop-follower-1.6.20' '1.6.20' 'fb1.6' @('foo_httpcontrol') 8891 $false
    $two = New-Loaded 'interop-follower-2.26.3-x64' '2.26.3-x64' 'fb2-x64' @() 8892 $false
    $all = @($leader, $one, $two)
    $followers = @($one, $two)
    foreach ($rig in $all) { [void](Start-Instance $rig) }
    foreach ($rig in $all) {
        $components = Invoke-Driver $rig 'components' @() 20
        foreach ($line in $components) { Note "$($rig.Name) loaded: $($line -replace "`t", ' | ')" }
        $modules = @(foreach ($line in $components) { ($line -split "`t")[0] })
        foreach ($expected in $rig.Loaded) {
            Assert-Rig (@($modules | Where-Object { $_ -like "$expected*" }).Count -gt 0) "$($rig.Name): $expected is loaded"
        }
        Assert-Rig (@($modules | Where-Object { $_ -like 'foo_unison*' }).Count -gt 0) "$($rig.Name): foo_unison is loaded"
        $answer = $null
        try { $answer = Invoke-Beefweb $rig 'Get' 'api/player' } catch { Note "$($rig.Name): beefweb did not answer: $($_.Exception.Message)" }
        if ($rig.Loaded -contains 'foo_beefweb') { Assert-Rig ($null -ne $answer) "$($rig.Name): beefweb answers on port $($rig.BeefwebPort)" }
        Save-RigScreenshot (Join-Path $Out "$($rig.Name)-started.png")
    }
    $http = $false
    try { $http = (Invoke-Http 'cmd=Stop') -eq 200 } catch { Note "httpcontrol did not answer: $($_.Exception.Message)" }
    Assert-Rig $http 'leader: httpcontrol answers on port 8888'

    Write-Rig '---- the leader''s playlists made through beefweb'
    foreach ($album in @('Album A', 'Album B', 'Album C')) {
        [void](Invoke-Beefweb $leader 'Post' 'api/playlists/add' @{ title = $album })
        $id = Get-BeefwebId $leader $album
        [void](Invoke-Beefweb $leader 'Post' "api/playlists/$id/items/add" @{ items = @($files[$album]); async = $false })
    }
    [void](Invoke-Beefweb $leader 'Post' 'api/playlists/add' @{ title = 'Album D' })
    $id = Get-BeefwebId $leader 'Album D'
    [void](Invoke-Beefweb $leader 'Post' "api/playlists/$id/items/add" @{ items = @($files['Album D']); async = $false })
    foreach ($album in $albums) {
        $list = Get-List $leader $album
        Assert-Rig ($list -and $list.Paths.Count -eq 10) "leader: $album has 10 tracks ($(if ($list) { $list.Paths.Count } else { 'missing' }))"
    }

    Write-Rig '---- roles: the leader and two followers'
    Set-Leader $leader $port
    foreach ($follower in $followers) {
        $follower.Own = Get-Lists $follower
        Note "$($follower.Name): its own playlists before following: $(@($follower.Own | ForEach-Object { Get-RigListText $_ }) -join ', ')"
        Set-Follower $follower $port
    }
    Assert-InStep $leader $followers 'the first sync'

    Write-Rig '---- the leader edits through beefweb'
    $a = Get-BeefwebId $leader 'Album A'
    $b = Get-BeefwebId $leader 'Album B'
    $c = Get-BeefwebId $leader 'Album C'
    [void](Invoke-Beefweb $leader 'Post' "api/playlists/$a/items/remove" @{ items = @(1, 4) })
    Assert-InStep $leader $followers 'two tracks removed from Album A'
    [void](Invoke-Beefweb $leader 'Post' "api/playlists/$b/items/move" @{ items = @(0, 1); targetIndex = 7 })
    Assert-InStep $leader $followers 'two tracks moved in Album B'
    [void](Invoke-Beefweb $leader 'Post' "api/playlists/$c/items/add" @{ items = @($files['Album A'][0], $files['Album A'][1]); index = 3; async = $false })
    Assert-InStep $leader $followers 'tracks of Album A added in the middle of Album C'
    [void](Invoke-Beefweb $leader 'Post' "api/playlists/$c/items/sort" @{ by = '%title%'; desc = $true })
    Assert-InStep $leader $followers 'Album C sorted by title, descending'
    [void](Invoke-Beefweb $leader 'Post' "api/playlists/$c" @{ title = 'Album C renamed' })
    Assert-InStep $leader $followers 'Album C renamed'

    Write-Rig '---- tracks from a cue sheet'
    [void](Invoke-Beefweb $leader 'Post' 'api/playlists/add' @{ title = 'Cue Album' })
    $cueId = Get-BeefwebId $leader 'Cue Album'
    [void](Invoke-Beefweb $leader 'Post' "api/playlists/$cueId/items/add" @{ items = @($files['Cue Album']); async = $false })
    $cueEntries = @((Invoke-Driver $leader 'dump' @() 30) | Where-Object { $_.StartsWith("E`t") -and $_ -like '*album.cue*' })
    Note "the leader's Cue Album: $($cueEntries -join ' / ')"
    $titles = 'First Song|Second Song|Third Song'
    Assert-Rig (Wait-RigUntil { (Get-Titles $leader 'Cue Album') -ceq $titles } 20) "leader: the cue sheet gave three tracks with their titles ('$(Get-Titles $leader 'Cue Album')')"
    Assert-InStep $leader $followers 'a playlist from a cue sheet'
    foreach ($follower in $followers) {
        $shown = Wait-RigUntil { (Get-Titles $follower 'Cue Album') -ceq $titles } 30
        Assert-Rig $shown "$($follower.Name): the cue tracks show their own titles ('$(Get-Titles $follower 'Cue Album')')"
    }

    Write-Rig '---- what httpcontrol answers when asked to add a file'
    [void](Get-ConsoleLines $leader -Clear)
    $probe = Get-List $leader 'Album C renamed'
    [void](Invoke-Http "cmd=SwitchPlaylist&param1=$($probe.Index)")
    $answer = Invoke-WebRequest -UseBasicParsing -Uri ("http://127.0.0.1:8888/?cmd=Browse&param1=" + [uri]::EscapeDataString($files['Album B'][0])) -TimeoutSec 20
    Start-Sleep -Seconds 2
    $after = Get-List $leader 'Album C renamed'
    Note "httpcontrol Browse of one file: HTTP $($answer.StatusCode), $($answer.Content.Length) bytes; the active playlist went from $($probe.Paths.Count) to $($after.Paths.Count) tracks"
    foreach ($line in (Get-ConsoleLines $leader)) { Note "leader console after Browse: $line" }
    $page = $answer.Content -replace '<[^>]+>', ' ' -replace '\s+', ' '
    $hint = [regex]::Match($page, '(?i)[^.]{0,80}(allow|denied|refus|not permitted|error)[^.]{0,80}').Value
    if ($hint) { Note "httpcontrol page says: $hint" }
    $added = $after.Paths.Count - $probe.Paths.Count
    Note "httpcontrol's Browse $(if ($added -ne 0) { "changed the active playlist by $added tracks" } else { 'added nothing to the active playlist' }); the followers must be in step either way"
    Assert-InStep $leader $followers "httpcontrol's Browse of one file ($added tracks added)"

    Write-Rig '---- the leader edits through httpcontrol'
    $bIndex = (Get-List $leader 'Album B').Index
    [void](Invoke-Http "cmd=SwitchPlaylist&param1=$bIndex")
    [void](Invoke-Http "cmd=Del&param1=0,2&param2=$bIndex")
    Assert-InStep $leader $followers 'httpcontrol deleted two tracks of Album B'
    [void](Invoke-Http 'cmd=Move&param1=3,4&param2=-2')
    Assert-InStep $leader $followers 'httpcontrol moved two tracks of Album B'
    [void](Invoke-Http "cmd=Undo&param1=$bIndex")
    Assert-InStep $leader $followers 'httpcontrol undid the last change of Album B'
    [void](Invoke-Http ('cmd=SortAscending&param1=' + [uri]::EscapeDataString('%title%')))
    Assert-InStep $leader $followers 'httpcontrol sorted Album B'

    Write-Rig '---- playback on a follower while the leader changes the playing playlist'
    $outputs = (Invoke-Beefweb $one 'Get' 'api/outputs').outputs
    $null_output = $null
    foreach ($type in @($outputs.types)) {
        foreach ($device in @($type.devices)) {
            if ($device.name -like '*Null*') { $null_output = @{ typeId = $type.id; deviceId = $device.id } }
        }
    }
    Note "$($one.Name) output devices: $((@($outputs.types) | ForEach-Object { $t = $_; @($t.devices) | ForEach-Object { "$($t.name)/$($_.name)" } }) -join ', ')"
    Assert-Rig ($null -ne $null_output) "$($one.Name): foobar2000's Null Output is offered (the VM has no sound device)"
    if ($null_output) { [void](Invoke-Beefweb $one 'Post' 'api/outputs/active' $null_output) }
    $oneA = Get-BeefwebId $one 'Album A'
    [void](Invoke-Beefweb $one 'Post' "api/player/play/$oneA/2")
    $playing = Wait-RigUntil { $p = (Invoke-Beefweb $one 'Get' 'api/player').player; $p.playbackState -eq 'playing' -and $p.activeItem.position -gt 0.5 } 15
    Assert-Rig $playing "$($one.Name): playing track 3 of its Album A mirror"
    $before = (Invoke-Beefweb $one 'Get' 'api/player').player.activeItem
    [void](Invoke-Beefweb $leader 'Post' "api/playlists/$a/items/remove" @{ items = @(2) })
    Assert-InStep $leader $followers 'the playing track removed from Album A on the leader'
    [void](Invoke-Beefweb $leader 'Post' "api/playlists/$a/items/sort" @{ by = '%title%'; desc = $true })
    Assert-InStep $leader $followers 'Album A reversed on the leader while it plays on a follower'
    $after = (Invoke-Beefweb $one 'Get' 'api/player').player
    Note "$($one.Name) player before: playlist $($before.playlistId) index $($before.index) at $($before.position) s; after: $($after.playbackState), index $($after.activeItem.index) at $($after.activeItem.position) s"
    Assert-Rig ($after.playbackState -eq 'playing') "$($one.Name): still playing after its mirror changed under it ($($after.playbackState))"
    [void](Invoke-Beefweb $leader 'Post' "api/playlists/remove/$a")
    Assert-InStep $leader @($two) 'Album A deleted on the leader while a follower plays it'
    $gone = Wait-RigUntil { -not (Get-List $one 'Album A') } 20
    Assert-Rig $gone "$($one.Name): the Album A mirror it was playing was deleted too"
    $state = (Invoke-Beefweb $one 'Get' 'api/player').player
    Note "$($one.Name) after its playing playlist was deleted: $($state.playbackState) at $($state.activeItem.position) s"
    Assert-Rig ($null -ne $state) "$($one.Name): still answers after the playlist it was playing was deleted"
    Assert-NoCopies $one 'no local copy of a mirror without changes of its own'
    [void](Invoke-Beefweb $one 'Post' 'api/player/stop')

    Write-Rig '---- a follower edits a mirror through beefweb'
    $oneB = Get-BeefwebId $one 'Album B'
    $removed = (Get-List $one 'Album B').Paths[0]
    [void](Invoke-Beefweb $one 'Post' "api/playlists/$oneB/items/remove" @{ items = @(0) })
    Start-Sleep -Seconds 4
    Assert-NoCopies $one 'no local copy for a track removed through beefweb'
    [void](Invoke-Beefweb $leader 'Post' "api/playlists/$b/items/add" @{ items = @($files['Album D'][9]); async = $false })
    Assert-InStep $leader @($two) 'a track added to Album B on the leader'
    $mirror = Get-List $one 'Album B'
    $leaderB = Get-List $leader 'Album B'
    $expected = @($leaderB.Paths | Where-Object { $_ -ne $removed })
    $kept = Wait-RigUntil { $m = Get-List $one 'Album B'; $m -and $m.Mirror -and (($m.Paths -join '|') -ceq ($expected -join '|')) } 20
    Assert-Rig $kept "$($one.Name): Album B has the leader's new track and still lacks the one removed here ($(Short (Get-List $one 'Album B').Paths))"

    Write-Rig '---- the leader deletes a playlist through beefweb'
    [void](Invoke-Beefweb $leader 'Post' "api/playlists/remove/$(Get-BeefwebId $leader 'Album C renamed')")
    Assert-InStep $leader @($two) 'Album C deleted on the leader'
    $gone = Wait-RigUntil { -not (Get-List $one 'Album C renamed') } 20
    Assert-Rig $gone "$($one.Name): its Album C mirror was deleted too"

    Write-Rig "---- $ChaosSeconds s of random edits through beefweb on the leader, and on a follower's Album D"
    $random = New-Object Random 2611
    $pool = @($files.Values | ForEach-Object { $_ })
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $edits = 0
    $failures = 0
    while ($watch.Elapsed.TotalSeconds -lt $ChaosSeconds) {
        try {
            $lists = @((Get-BeefwebLists $leader) | Where-Object { $_.title -like 'Album*' })
            $list = $lists[$random.Next($lists.Count)]
            $count = [int]$list.itemCount
            switch ($random.Next(6)) {
                0 { [void](Invoke-Beefweb $leader 'Post' "api/playlists/$($list.id)/items/add" @{ items = @($pool[$random.Next($pool.Count)]); index = $random.Next($count + 1); async = $false }) }
                1 { if ($count -gt 2) { [void](Invoke-Beefweb $leader 'Post' "api/playlists/$($list.id)/items/remove" @{ items = @($random.Next($count)) }) } }
                2 { if ($count -gt 1) { [void](Invoke-Beefweb $leader 'Post' "api/playlists/$($list.id)/items/move" @{ items = @($random.Next($count)); targetIndex = $random.Next($count) }) } }
                3 { [void](Invoke-Beefweb $leader 'Post' "api/playlists/$($list.id)/items/sort" @{ by = $(if ($random.Next(2) -eq 0) { '%title%' } else { '%filename%' }); desc = ($random.Next(2) -eq 0) }) }
                4 {
                    $mine = Get-BeefwebId $one 'Album D'
                    $own = @((Get-BeefwebLists $one) | Where-Object { $_.id -eq $mine })[0]
                    if ([int]$own.itemCount -gt 1) { [void](Invoke-Beefweb $one 'Post' "api/playlists/$mine/items/move" @{ items = @($random.Next([int]$own.itemCount)); targetIndex = $random.Next([int]$own.itemCount) }) }
                }
                5 { Start-Sleep -Milliseconds 700 }
            }
            $edits++
        } catch {
            $failures++
            if ($failures -le 5) { Note "a random edit failed: $($_.Exception.Message)" }
        }
        Start-Sleep -Milliseconds ($random.Next(150, 450))
    }
    Note "random edits: $edits made, $failures failed"
    Assert-Rig ($failures -le [math]::Max(3, [int]($edits / 50))) "random edits went through beefweb ($failures of $($edits + $failures) failed)"
    Assert-InStep $leader @($two) 'the random edits' @() 60
    $script:oneProblems = 'not compared'
    $settled = Wait-RigUntil { $script:oneProblems = Get-Differences $leader $one @('Album B', 'Album D'); $script:oneProblems -eq '' } 60
    Assert-Rig $settled "$($one.Name): every mirror without changes of its own is in step after the random edits, Album B and Album D are there once each, and besides them only its own playlists$(if (-not $settled) { ' - ' + $script:oneProblems })"
    $oneD = Get-List $one 'Album D'
    $leaderD = Get-List $leader 'Album D'
    $sameTracks = $oneD -and $leaderD -and ((@($oneD.Paths | Sort-Object) -join '|') -ceq (@($leaderD.Paths | Sort-Object) -join '|'))
    Assert-Rig ($oneD -and $oneD.Mirror -and $sameTracks) "$($one.Name): Album D, reordered here during the random edits, holds the leader's tracks in an order of its own ($(if ($oneD) { $oneD.Paths.Count } else { 'missing' }) against $(if ($leaderD) { $leaderD.Paths.Count } else { 'missing' }))"
    Assert-NoCopies $one 'no local copies after the random edits'

    Write-Rig '---- console'
    foreach ($rig in $all) {
        $problems = Get-FailureLines (Read-RigConsole $rig)
        foreach ($line in $problems) { Note "$($rig.Name) console: $line" }
        Assert-Rig ($problems.Count -eq 0) "$($rig.Name): none of the lines that mean a failure in the console before the restart ($($problems.Count))"
    }

    Write-Rig '---- closing and starting again'
    Close-Rigs $all
    foreach ($rig in $all) { [void](Start-Instance $rig) }
    foreach ($follower in $followers) {
        Wait-Follows $follower
    }
    Assert-InStep $leader @($two) 'the restart'
    $after = Get-Differences $leader $one @('Album B', 'Album D')
    Assert-Rig ($after -eq '') "$($one.Name): in step after the restart, Album B and Album D there once each, and besides the mirrors only its own playlists$(if ($after) { ' - ' + $after })"
    Close-Rigs $all
} catch {
    Assert-Rig $false "interop stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'interop-stopped.png')
} finally {
    Remove-Item Env:\BEEFWEB_CONFIG_FILE -ErrorAction SilentlyContinue
    Complete-RigRun $Out
}

#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [int]$ChaosSeconds = 90
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$idRole = 1101
$idPort = 1103
$idStatus = 1106
$idMain = 1109
$idAddress = 1112
$mirrorProperty = '9B526E5C-C5B7-4FE6-B2E7-C4DDFC882998'
$cache = Join-Path $root 'cache'
$sets = Join-Path $cache 'components'
$bin = Join-Path $root 'build\bin'
$music = Join-Path $root 'music'
$port = 48093
$albums = @('Album A', 'Album B', 'Album C', 'Album D')
$ignored = @('selection', 'library viewer selection')
$productFailures = @('foobar2000 did not allow', 'did not save its configuration', 'was left behind', 'cannot serve followers')

function Note($text) { Write-Rig "note: $text" }

function Wait-Until {
    param([scriptblock]$Condition, [double]$TimeoutSeconds = 20)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while ($watch.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        if (& $Condition) { return $true }
        Start-Sleep -Milliseconds 250
    }
    return $false
}

function New-Wav([string]$path, [int]$seconds, [int]$tone) {
    $rate = 8000
    $size = $rate * $seconds
    $data = New-Object byte[] $size
    for ($i = 0; $i -lt $size; $i++) { $data[$i] = [byte](128 + [math]::Round(20 * [math]::Sin(2 * [math]::PI * $tone * $i / $rate))) }
    $stream = [IO.File]::Create($path)
    try {
        $writer = New-Object IO.BinaryWriter($stream)
        $writer.Write([Text.Encoding]::ASCII.GetBytes('RIFF'))
        $writer.Write([int](36 + $size))
        $writer.Write([Text.Encoding]::ASCII.GetBytes('WAVEfmt '))
        $writer.Write([int]16)
        $writer.Write([int16]1)
        $writer.Write([int16]1)
        $writer.Write([int]$rate)
        $writer.Write([int]$rate)
        $writer.Write([int16]1)
        $writer.Write([int16]8)
        $writer.Write([Text.Encoding]::ASCII.GetBytes('data'))
        $writer.Write([int]$size)
        $writer.Write($data)
        $writer.Flush()
    } finally {
        $stream.Close()
    }
}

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
    return (@((Invoke-Driver $rig 'titles' @("$($list.Index)", '%title%')) | Where-Object { $_.StartsWith("T`t") } | ForEach-Object { ($_ -split "`t", 2)[1] }) -join '|')
}

function New-Instance([string]$name, [string]$installer, [string]$platform, [string]$set, [string[]]$skip, [int]$beefweb, [bool]$httpTemplates) {
    $rig = New-Rig -Root (Join-Path $root 'rigs') -Name $name -Installer (Join-Path $cache $installer) -Platform $platform
    Add-RigComponent $rig (Join-Path $bin "$platform\foo_unison_testdriver.dll")
    Add-RigComponent $rig (Join-Path $bin "$platform\foo_unison.dll")
    $userFolder = Join-Path $rig.Profile $(if ($platform -eq 'x64') { 'user-components-x64' } else { 'user-components' })
    New-Item -ItemType Directory -Force $userFolder | Out-Null
    $loaded = New-Object System.Collections.Generic.List[string]
    foreach ($component in (Get-ChildItem (Join-Path $sets $set) -Directory)) {
        if ($skip -contains $component.Name) { continue }
        Copy-Item $component.FullName $userFolder -Recurse -Force
        $loaded.Add($component.Name)
    }
    if ($httpTemplates) { Copy-Item (Join-Path $sets 'profile-1.6\foo_httpcontrol_data') $rig.Profile -Recurse -Force }
    $config = Join-Path $rig.Dir 'beefweb.json'
    $settings = [ordered]@{ port = $beefweb; allowRemote = $false; musicDirs = @($music) }
    [IO.File]::WriteAllText($config, ($settings | ConvertTo-Json -Compress), (New-Object Text.UTF8Encoding $false))
    $rig | Add-Member -NotePropertyName BeefwebPort -NotePropertyValue $beefweb
    $rig | Add-Member -NotePropertyName BeefwebConfig -NotePropertyValue $config
    $rig | Add-Member -NotePropertyName Expected -NotePropertyValue $loaded.ToArray()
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

function Get-Snapshot($rig) {
    $lists = New-Object System.Collections.Generic.List[object]
    $current = $null
    foreach ($line in (Invoke-Driver $rig 'dump' @($mirrorProperty) 60)) {
        if ($line.StartsWith("P`t")) {
            $parts = $line -split "`t"
            $current = [pscustomobject]@{ Index = [int]$parts[1]; Name = $parts[2]; Mirror = $false; Paths = New-Object System.Collections.Generic.List[string] }
            $lists.Add($current)
        } elseif ($line.StartsWith("X`t") -and $current) {
            $current.Mirror = $true
        } elseif ($line.StartsWith("E`t") -and $current) {
            $current.Paths.Add((($line -split "`t", 3)[2] -replace '\\\\', '\'))
        }
    }
    return ,$lists.ToArray()
}

function Get-List($rig, [string]$name) {
    $found = @((Get-Snapshot $rig) | Where-Object { $_.Name -ceq $name })
    if ($found.Count -eq 0) { return $null }
    return $found[0]
}

function Short($paths) {
    return (@($paths | ForEach-Object { $parts = $_ -split '\\'; ($parts[-2] -replace 'Album ', '') + ([IO.Path]::GetFileNameWithoutExtension($parts[-1]) -replace ' Track', '') }) -join ' ')
}

function Get-NameOnly($lists, [string[]]$skip) {
    return ,@($lists | ForEach-Object { if ($skip -ccontains $_.Name) { [pscustomobject]@{ Name = $_.Name; Mirror = $_.Mirror; Paths = @() } } else { $_ } })
}

function Get-Differences($leader, $follower, [string[]]$skip) {
    $shared = Get-NameOnly @((Get-Snapshot $leader) | Where-Object { $ignored -notcontains $_.Name.ToLowerInvariant() }) $skip
    $lists = Get-NameOnly (Get-Snapshot $follower) $skip
    return (Get-RigFollowerDifference -Shared $shared -Own $follower.Own -Lists $lists -OwnMayBeAdopted)
}

function Assert-InStep($leader, $followers, [string]$what, [string[]]$skip = @(), [double]$timeout = 30) {
    foreach ($follower in $followers) {
        $script:problems = 'not compared'
        $same = Wait-Until { $script:problems = Get-Differences $leader $follower $skip; $script:problems -eq '' } $timeout
        Assert-Rig $same "$($follower.Name) in step with the leader after ${what}: every playlist it shares mirrored once, and besides them exactly the follower's own playlists$(if (-not $same) { ' - ' + $script:problems })"
    }
}

function Get-OwnDifference($rig) {
    $lists = Get-Snapshot $rig
    $mirrorNames = [string[]]@($lists | Where-Object { $_.Mirror } | ForEach-Object { $_.Name })
    return (Compare-RigLists $rig.Own @($lists | Where-Object { -not $_.Mirror }) -MayBeGone $mirrorNames)
}

function Get-ConsoleProblems($rig) {
    $lines = @((Invoke-Driver $rig 'console') | Where-Object { $_ -like "L`t*" } | ForEach-Object { ($_ -split "`t", 2)[1] })
    return @($lines | Where-Object { $line = $_; @($productFailures | Where-Object { $line.IndexOf($_, [StringComparison]::Ordinal) -ge 0 }).Count -gt 0 })
}

$all = @()
try {
    Write-Rig '---- music: 4 albums of 10 thirty-second WAV files'
    $files = New-Music
    Note "music in $music"

    Write-Rig '---- three foobar2000 installs with the components of Jon''s PCs'
    $leader = New-Instance 'interop-leader-1.6.20' 'foobar2000_v1.6.20.exe' 'Win32' 'fb1.6' @() 8890 $true
    $one = New-Instance 'interop-follower-1.6.20' 'foobar2000_v1.6.20.exe' 'Win32' 'fb1.6' @('foo_httpcontrol') 8891 $false
    $two = New-Instance 'interop-follower-2.26.3-x64' 'foobar2000-x64_v2.26.3.exe' 'x64' 'fb2-x64' @() 8892 $false
    $all = @($leader, $one, $two)
    $followers = @($one, $two)
    foreach ($rig in $all) { [void](Start-Instance $rig) }
    foreach ($rig in $all) {
        $components = Invoke-Driver $rig 'components' @() 20
        foreach ($line in $components) { Note "$($rig.Name) loaded: $($line -replace "`t", ' | ')" }
        $modules = @(foreach ($line in $components) { ($line -split "`t")[0] })
        foreach ($expected in $rig.Expected) {
            Assert-Rig (@($modules | Where-Object { $_ -like "$expected*" }).Count -gt 0) "$($rig.Name): $expected is loaded"
        }
        Assert-Rig (@($modules | Where-Object { $_ -like 'foo_unison*' }).Count -gt 0) "$($rig.Name): foo_unison is loaded"
        $answer = $null
        try { $answer = Invoke-Beefweb $rig 'Get' 'api/player' } catch { Note "$($rig.Name): beefweb did not answer: $($_.Exception.Message)" }
        if ($rig.Expected -contains 'foo_beefweb') { Assert-Rig ($null -ne $answer) "$($rig.Name): beefweb answers on port $($rig.BeefwebPort)" }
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
    Assert-Rig (Open-UnisonPage $leader) 'leader: the page opens'
    Assert-Rig ((Set-PageChoice $leader $idRole 1) -and (Set-PageText $leader $idPort "$port") -and (Push-RigApply $leader)) 'leader: Leader applied'
    Assert-Rig (Wait-Until { (Get-PageText $leader $idStatus) -like "Listening on port $port.*" } 20) "leader listens: '$(Get-PageText $leader $idStatus)'"
    Assert-Rig (Close-UnisonPage $leader) "$($leader.Name): the page closes"
    foreach ($follower in $followers) {
        $follower | Add-Member -NotePropertyName Own -NotePropertyValue (Get-Snapshot $follower) -Force
        Note "$($follower.Name): its own playlists before following: $(@($follower.Own | ForEach-Object { Get-RigListText $_ }) -join ', ')"
        Assert-Rig (Open-UnisonPage $follower) "$($follower.Name): the page opens"
        $done = Set-PageChoice $follower $idRole 2
        Start-Sleep -Seconds 3
        $done = (Set-PageChoice $follower $idMain 0) -and (Set-PageText $follower $idAddress "127.0.0.1:$port") -and $done
        Assert-Rig ($done -and (Push-RigApply $follower)) "$($follower.Name): Follower applied"
        Assert-Rig (Wait-Until { (Get-PageText $follower $idStatus) -like 'Connected to *' } 30) "$($follower.Name) follows: '$(Get-PageText $follower $idStatus)'"
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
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
    Assert-Rig (Wait-Until { (Get-Titles $leader 'Cue Album') -ceq $titles } 20) "leader: the cue sheet gave three tracks with their titles ('$(Get-Titles $leader 'Cue Album')')"
    Assert-InStep $leader $followers 'a playlist from a cue sheet'
    foreach ($follower in $followers) {
        $shown = Wait-Until { (Get-Titles $follower 'Cue Album') -ceq $titles } 30
        Assert-Rig $shown "$($follower.Name): the cue tracks show their own titles ('$(Get-Titles $follower 'Cue Album')')"
    }

    Write-Rig '---- what httpcontrol answers when asked to add a file'
    $leaderEarly = @(Get-ConsoleProblems $leader)
    [void](Invoke-Driver $leader 'console' @('clear'))
    $probe = Get-List $leader 'Album C renamed'
    [void](Invoke-Http "cmd=SwitchPlaylist&param1=$($probe.Index)")
    $answer = Invoke-WebRequest -UseBasicParsing -Uri ("http://127.0.0.1:8888/?cmd=Browse&param1=" + [uri]::EscapeDataString($files['Album B'][0])) -TimeoutSec 20
    Start-Sleep -Seconds 2
    $after = Get-List $leader 'Album C renamed'
    Note "httpcontrol Browse of one file: HTTP $($answer.StatusCode), $($answer.Content.Length) bytes; the active playlist went from $($probe.Paths.Count) to $($after.Paths.Count) tracks"
    foreach ($line in @((Invoke-Driver $leader 'console') | Where-Object { $_ -like "L`t*" })) { Note "leader console after Browse: $(($line -split "`t", 2)[1])" }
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
    $playing = Wait-Until { $p = (Invoke-Beefweb $one 'Get' 'api/player').player; $p.playbackState -eq 'playing' -and $p.activeItem.position -gt 0.5 } 15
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
    $gone = Wait-Until { -not (Get-List $one 'Album A') } 20
    Assert-Rig $gone "$($one.Name): the Album A mirror it was playing was deleted too"
    $state = (Invoke-Beefweb $one 'Get' 'api/player').player
    Note "$($one.Name) after its playing playlist was deleted: $($state.playbackState) at $($state.activeItem.position) s"
    Assert-Rig ($null -ne $state) "$($one.Name): still answers after the playlist it was playing was deleted"
    $copies = Get-OwnDifference $one
    Assert-Rig ($copies -eq '') "$($one.Name): no local copy of a mirror without changes of its own, and no other playlist beside its own and the mirrors$(if ($copies) { ' - ' + $copies })"
    [void](Invoke-Beefweb $one 'Post' 'api/player/stop')

    Write-Rig '---- a follower edits a mirror through beefweb'
    $oneB = Get-BeefwebId $one 'Album B'
    $removed = (Get-List $one 'Album B').Paths[0]
    [void](Invoke-Beefweb $one 'Post' "api/playlists/$oneB/items/remove" @{ items = @(0) })
    Start-Sleep -Seconds 4
    $copies = Get-OwnDifference $one
    Assert-Rig ($copies -eq '') "$($one.Name): no local copy for a track removed through beefweb, and no other playlist beside its own and the mirrors$(if ($copies) { ' - ' + $copies })"
    [void](Invoke-Beefweb $leader 'Post' "api/playlists/$b/items/add" @{ items = @($files['Album D'][9]); async = $false })
    Assert-InStep $leader @($two) 'a track added to Album B on the leader'
    $mirror = Get-List $one 'Album B'
    $leaderB = Get-List $leader 'Album B'
    $expected = @($leaderB.Paths | Where-Object { $_ -ne $removed })
    $kept = Wait-Until { $m = Get-List $one 'Album B'; $m -and $m.Mirror -and (($m.Paths -join '|') -ceq ($expected -join '|')) } 20
    Assert-Rig $kept "$($one.Name): Album B has the leader's new track and still lacks the one removed here ($(Short (Get-List $one 'Album B').Paths))"

    Write-Rig '---- the leader deletes a playlist through beefweb'
    [void](Invoke-Beefweb $leader 'Post' "api/playlists/remove/$(Get-BeefwebId $leader 'Album C renamed')")
    Assert-InStep $leader @($two) 'Album C deleted on the leader'
    $gone = Wait-Until { -not (Get-List $one 'Album C renamed') } 20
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
    $settled = Wait-Until { $script:oneProblems = Get-Differences $leader $one @('Album B', 'Album D'); $script:oneProblems -eq '' } 60
    Assert-Rig $settled "$($one.Name): every mirror without changes of its own is in step after the random edits, Album B and Album D are there once each, and besides them only its own playlists$(if (-not $settled) { ' - ' + $script:oneProblems })"
    $oneD = Get-List $one 'Album D'
    $leaderD = Get-List $leader 'Album D'
    $sameTracks = $oneD -and $leaderD -and ((@($oneD.Paths | Sort-Object) -join '|') -ceq (@($leaderD.Paths | Sort-Object) -join '|'))
    Assert-Rig ($oneD -and $oneD.Mirror -and $sameTracks) "$($one.Name): Album D, reordered here during the random edits, holds the leader's tracks in an order of its own ($(if ($oneD) { $oneD.Paths.Count } else { 'missing' }) against $(if ($leaderD) { $leaderD.Paths.Count } else { 'missing' }))"
    $copies = Get-OwnDifference $one
    Assert-Rig ($copies -eq '') "$($one.Name): no local copies after the random edits, and no other playlist beside its own and the mirrors$(if ($copies) { ' - ' + $copies })"

    Write-Rig '---- console'
    foreach ($rig in $all) {
        $problems = @(Get-ConsoleProblems $rig)
        if ($rig -eq $leader) { $problems = @($leaderEarly) + $problems }
        foreach ($line in $problems) { Note "$($rig.Name) console: $line" }
        Assert-Rig ($problems.Count -eq 0) "$($rig.Name): none of Unison's failure lines ('$($productFailures -join "', '")') in the console since the test driver started ($($problems.Count))"
    }

    Write-Rig '---- closing and starting again'
    foreach ($rig in $all) {
        $stopped = Stop-Rig $rig
        Assert-Rig $stopped.Clean "$($rig.Name) closes cleanly ($($stopped.Milliseconds) ms, exit code $($stopped.ExitCode))"
        Assert-Rig ((Get-RigCrashReports $rig).Count -eq 0) "$($rig.Name): no crash report"
    }
    foreach ($rig in $all) { [void](Start-Instance $rig) }
    foreach ($follower in $followers) {
        Assert-Rig (Open-UnisonPage $follower) "$($follower.Name): the page opens after the restart"
        Assert-Rig (Wait-Until { (Get-PageText $follower $idStatus) -like 'Connected to *' } 30) "$($follower.Name) follows again: '$(Get-PageText $follower $idStatus)'"
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes after the restart"
    }
    Assert-InStep $leader @($two) 'the restart'
    $after = Get-Differences $leader $one @('Album B', 'Album D')
    Assert-Rig ($after -eq '') "$($one.Name): in step after the restart, Album B and Album D there once each, and besides the mirrors only its own playlists$(if ($after) { ' - ' + $after })"
    foreach ($rig in $all) {
        $problems = @(Get-ConsoleProblems $rig)
        foreach ($line in $problems) { Note "$($rig.Name) console after the restart: $line" }
        Assert-Rig ($problems.Count -eq 0) "$($rig.Name): none of Unison's failure lines in the console after the restart ($($problems.Count))"
    }
    foreach ($rig in $all) {
        $stopped = Stop-Rig $rig
        Assert-Rig $stopped.Clean "$($rig.Name) closes cleanly again ($($stopped.Milliseconds) ms, exit code $($stopped.ExitCode))"
        Assert-Rig ((Get-RigCrashReports $rig).Count -eq 0) "$($rig.Name): still no crash report"
    }
} catch {
    Assert-Rig $false "interop stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'interop-stopped.png')
} finally {
    foreach ($rig in $all) { Stop-RigHard $rig }
    Remove-Item Env:\BEEFWEB_CONFIG_FILE -ErrorAction SilentlyContinue
    Complete-RigRun $Out
}

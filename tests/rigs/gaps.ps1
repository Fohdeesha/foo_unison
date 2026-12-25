#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$networkKey = 'gaps key'
$music = Join-Path $root 'gaps-music'
$port = 48211
$movedPort = 48215
$httpPort = 48219
$firstDiscovery = Get-RigDiscoveryPort
$movedDiscovery = $firstDiscovery + 1000
$streamPath = "http://127.0.0.1:$httpPort/stream.mp3"
function Assert-InStep($rig, [string]$name, [string]$what, [double]$timeout = 20) {
    $source = Get-List $leader $name
    $expected = if ($source) { [string[]]@($source.Paths) } else { [string[]]@() }
    $same = Wait-RigUntil { $list = Get-List $rig $name 'mirror'; $null -ne $list -and (($list.Paths -join '|') -ceq ($expected -join '|')) } $timeout
    $list = Get-List $rig $name 'mirror'
    $seen = if ($list) { "$($list.Paths.Count) tracks" } else { 'no mirror' }
    Assert-Rig ($same -and $null -ne $source) "$($rig.Name): $what ('$name' is a mirror of the leader's $($expected.Count) tracks; seen: $seen)"
}

function Set-FollowerText($rig, [int]$id, [string]$text, [string]$what) {
    Assert-Rig (Open-UnisonPage $rig) "$($rig.Name): the page opens"
    Assert-Rig ((Set-PageTyped $rig $id $text) -and (Push-RigApply $rig)) "$($rig.Name): $what applied"
    Assert-Rig (Wait-RigUntil { (Get-Status $rig) -like $say.Connected } 40) "$($rig.Name) follows again after the role restarted: '$(Get-Status $rig)'"
    Assert-Rig (Close-UnisonPage $rig) "$($rig.Name): the page closes"
}

function Set-FollowerTags($rig, [bool]$on) {
    Assert-Rig (Open-UnisonPage $rig) "$($rig.Name): the page opens"
    $done = [RigWindows]::SetChecked([uint32]$rig.Process.Id, $titlePage, $idTags, $on)
    Assert-Rig ($done -and (Push-RigApply $rig)) "$($rig.Name): 'Read the tags of new tracks' switched $(if ($on) { 'on' } else { 'off' }) and applied"
    Assert-Rig (Wait-RigUntil { (Get-Status $rig) -like $say.Connected } 40) "$($rig.Name) follows again: '$(Get-Status $rig)'"
    Assert-Rig (Close-UnisonPage $rig) "$($rig.Name): the page closes"
}

function Set-LeaderText($rig, [int]$id, [string]$text, [string]$what, [int]$listenPort) {
    Assert-Rig (Open-UnisonPage $rig) "$($rig.Name): the page opens"
    Assert-Rig ((Set-PageTyped $rig $id $text) -and (Push-RigApply $rig)) "$($rig.Name): $what applied"
    Assert-Rig (Wait-RigUntil { (Get-Status $rig) -like ($say.Listening -f $listenPort) } 30) "$($rig.Name) listens: '$(Get-Status $rig)'"
    $status = Get-Status $rig
    Assert-Rig (Close-UnisonPage $rig) "$($rig.Name): the page closes"
    return $status
}

function Read-Options($rig) {
    if (-not (Open-Options $rig)) { return 'the window did not open' }
    $id = [uint32]$rig.Process.Id
    $order = [RigWindows]::ControlChecked($id, $titleOptions, $idOrder)
    $removed = [RigWindows]::ControlChecked($id, $titleOptions, $idRemoved)
    $added = [RigWindows]::ControlChecked($id, $titleOptions, $idAdded)
    if (-not (Close-Options $rig 'Cancel')) { return 'the window did not close' }
    return "$order,$removed,$added"
}

function Assert-Options($rig, [string]$when) {
    Assert-Rig (Open-UnisonPage $rig) "$($rig.Name): the page opens"
    $state = Read-Options $rig
    Assert-Rig ($state -eq '0,1,0') "T40: $($rig.Name) $when the mirror options are as set: moving off, removing on, adding off (moving,removing,adding = $state)"
    Assert-Rig (Close-UnisonPage $rig) "$($rig.Name): the page closes"
}

function Get-Finished($rig) {
    $names = Get-BackupNames $rig "* $($reason.Following)*"
    return ,@($names | Where-Object { $_ -notlike '*.writing' })
}

function Get-Writing($rig) {
    return ,(Get-BackupNames $rig '*.writing')
}

function Invoke-QuickApply($rig) {
    return (Wait-RigUntil { Invoke-RigButton $rig $titlePage 'Apply' } 5)
}

function Set-QuickRole($rig, [int]$role) {
    if (-not (Set-PageChoice $rig $idRole $role)) { return $false }
    if (-not (Invoke-QuickApply $rig)) { return $false }
    if ($role -eq $roleOff) { return (Wait-RigUntil { (Get-Status $rig) -like $say.Off } 5) }
    return (Wait-RigUntil { $text = Get-Status $rig; $text -and $text -notlike $say.Off -and $text -notlike $say.PressApply } 5)
}

function Get-ModalDepth($rig) {
    return [int](Get-Field (Invoke-Driver $rig 'info') 'modal_depth')
}

function Get-Lengths($rig, [string]$name) {
    $list = Get-List $rig $name 'mirror'
    if (-not $list) { return ,@() }
    $lines = Invoke-Driver $rig 'titles' @("$($list.Index)", '[%length_seconds%]') 60
    return ,@($lines | Where-Object { $_.StartsWith("T`t") } | ForEach-Object { $_.Substring(2) })
}

function Get-KnownCount($values) {
    return @($values | Where-Object { $_ -ne '' }).Count
}

function Get-SearchResult($rig) {
    if (-not (Push-PageButton $rig $idSearch)) { return 'Search could not be pressed' }
    [void](Wait-RigUntil { (Get-Status $rig) -like $say.SearchDone } 10)
    return (Get-Status $rig)
}

function New-Music {
    if (Test-Path $music) { Remove-Item $music -Recurse -Force }
    $made = @{}
    foreach ($album in @('Wav A', 'Wav B')) {
        $folder = Join-Path $music $album
        New-Item -ItemType Directory -Force $folder | Out-Null
        $files = @(1..$(if ($album -eq 'Wav A') { 10 } else { 1200 }) | ForEach-Object { Join-Path $folder ('{0:D4}.wav' -f $_) })
        New-Wav $files[0] 1 440
        foreach ($file in $files) { if ($file -ne $files[0]) { [IO.File]::Copy($files[0], $file) } }
        $made[$album] = $files
    }
    return $made
}

function Test-Schedule([string]$who, [double[]]$times) {
    Note "T35: $who tried the leader's last address $($times.Count) times, at $(@($times | ForEach-Object { [math]::Round($_, 1) }) -join ', ') s after the leader went away"
    Assert-Rig ($times.Count -ge 3) "T35: $who kept trying the leader's last address by TCP while the leader was away ($($times.Count) tries seen)"
    if ($times.Count -lt 2) { return }
    $first = $times[1] - $times[0]
    Assert-Rig ($first -le 20) "T35: $who started with short waits (first gap seen $([math]::Round($first, 1)) s; the plan: 2 s, 5 s, 15 s, then 30 s)"
    $late = @(for ($i = 1; $i -lt $times.Count; $i++) { if ($times[$i - 1] -ge 22) { $times[$i] - $times[$i - 1] } })
    $wrong = @($late | Where-Object { $_ -lt 27 -or $_ -gt 37 })
    Assert-Rig ($late.Count -ge 1 -and $wrong.Count -eq 0) "T35: once it had waited a while $who tried only every 30 s (gaps $(@($late | ForEach-Object { [math]::Round($_, 1) }) -join ', ') s)"
}

try {
    Write-Rig '---- music: 10 and 1200 WAV files of one second'
    $files = New-Music
    Note "music in $music"

    Write-Rig '---- a 1.6.20 leader, a 1.6.20 follower on 127.0.0.1 and a 2.26.3 x64 follower on 127.0.0.2'
    $leader = New-Instance 'gaps-leader-1.6.20' '1.6.20' -TimeoutSeconds 90
    $one = New-Instance 'gaps-follower-1.6.20' '1.6.20' -TimeoutSeconds 90
    $two = New-Instance 'gaps-follower-2.26.3-x64' '2.26.3-x64' -TimeoutSeconds 90
    $followers = @($one, $two)

    [void](Add-Playlist $leader 'Rock' (Tracks 'Rock' (1..5)))
    [void](Add-Playlist $leader 'Jazz' (Tracks 'Jazz' (1..4)))
    [void](Add-Playlist $leader 'Pop' (Tracks 'Pop' (1..3)))
    [void](Add-Playlist $leader 'Folk' (Tracks 'Folk' (1..3)))
    [void](Add-Playlist $leader 'Blues' (Tracks 'Blues' (1..3)))
    [void](Add-Playlist $leader 'Soul' (Tracks 'Soul' (1..3)))
    [void](Add-Playlist $leader 'Sync' (Tracks 'Sync' (1..4)))
    [void](Add-Playlist $leader 'Locked' (Tracks 'Locked' (1..4)))
    $shared = @('Rock', 'Jazz', 'Pop', 'Folk', 'Blues', 'Soul', 'Sync', 'Locked')

    Set-Leader $leader $port 'Gaps leader'

    Assert-Rig (Set-RigSetting $one $verboseSetting '1') "$($one.Name): the verbose log switch is on (Advanced preferences)"
    Assert-Rig (Open-UnisonPage $one) "$($one.Name): the page opens"
    Assert-Rig ((Set-PageText $one $idDelay '1') -and (Set-PageText $one $idFallback '0') -and (Push-RigApply $one)) "$($one.Name): autosave after 1 minute, no fallback save"
    Assert-Rig (Close-UnisonPage $one) "$($one.Name): the page closes"
    foreach ($follower in $followers) { $follower.Own = Get-Lists $follower }
    $one | Add-Member -NotePropertyName Label -NotePropertyValue 'Gaps one'
    $two | Add-Member -NotePropertyName Label -NotePropertyValue 'Gaps two'
    Set-Follower $one $port -Name $one.Label
    Set-Follower $two $port -At '127.0.0.2' -Name $two.Label
    foreach ($follower in $followers) {
        foreach ($name in $shared) { Assert-InStep $follower $name 'the first sync' 30 }
        Assert-NoCopies $follower 'after the first sync'
    }

    Write-Rig '---- T40: the verbose log switch writes per-step lines'
    $oneDetail = Get-LineCount $one $say.LogList
    $twoDetail = Get-LineCount $two $say.LogList
    $twoAny = Get-LineCount $two '*'
    Assert-Rig ($oneDetail -ge 1) "T40: $($one.Name), verbose on, wrote per-message lines during its first sync ($oneDetail 'playlist list ... arrived' lines)"
    Assert-Rig ($twoAny -ge 1 -and $twoDetail -eq 0) "T40: $($two.Name), verbose off, wrote its ordinary lines ($twoAny) and no per-message line ($twoDetail)"
    Assert-Rig (Set-RigSetting $two $verboseSetting '1') "$($two.Name): the verbose log switch is turned on while it runs"
    Add-Items $leader (Find-Index $leader 'Folk') (Tracks 'Folk' 4)
    Assert-InStep $two 'Folk' 'a track added to Folk on the leader arrived'
    $seen = Wait-RigUntil { (Get-LineCount $two $say.LogList) -ge 1 } 15
    Assert-Rig $seen "T40: $($two.Name) writes per-message lines as soon as the switch is on ($(Get-LineCount $two $say.LogList))"

    Write-Rig '---- the mirror options set away from their defaults on both followers: moving off, removing on, adding off'
    foreach ($follower in $followers) {
        Assert-Rig (Open-UnisonPage $follower) "$($follower.Name): the page opens"
        Assert-Rig (Set-Options $follower $false $true $false) "$($follower.Name): moving off, removing on, adding off, in the mirror options window"
        Assert-Rig (Push-RigApply $follower) "$($follower.Name): Apply"
        Assert-Rig (Wait-RigUntil { (Get-Status $follower) -like $say.Connected } 40) "$($follower.Name) follows again: '$(Get-Status $follower)'"
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
        Assert-Options $follower 'right after Apply:'
    }

    Write-Rig '---- T42: a backup still waiting when its follower stops is not written; a backup being written is aborted at close'
    $spare = New-Instance 'gaps-backup-2.26.3-x64' '2.26.3-x64' -TimeoutSeconds 90
    Assert-Rig (Set-RigSetting $spare $verboseSetting '1') "$($spare.Name): the verbose log switch is on"
    $bigFile = Join-Path $Out 'gaps-big.txt'
    $bigLines = New-Object 'string[]' 150000
    for ($i = 0; $i -lt $bigLines.Length; $i++) { $bigLines[$i] = 'file://C:\Gaps Backup Test\A Rather Long Folder Name For Timing The Backup Of Every Playlist\Disc {0}\{1:D6} A Rather Long Track Title So That Each Entry Holds About Two Hundred Bytes.flac' -f ($i % 9 + 1), $i }
    [IO.File]::WriteAllLines($bigFile, $bigLines, (New-Object Text.UTF8Encoding $false))
    $bigLines = $null
    foreach ($n in 1..4) {
        $index = (Invoke-Driver $spare 'create' @("Big $n"))[0]
        $added = Invoke-Driver $spare 'additemsfile' @($index, 'end', $bigFile) 180
        Note "$($spare.Name): Big $n filled: $($added -join ' ' -replace "`t", ' ')"
    }
    Remove-Item $bigFile -Force
    Assert-Rig (Open-UnisonPage $spare) "$($spare.Name): the page opens"
    $done = Set-PageChoice $spare $idRole $roleFollower
    Start-Sleep -Seconds 3
    $done = (Enter-Address $spare "127.0.0.1:$port") -and $done
    $watch = [Diagnostics.Stopwatch]::StartNew()
    Assert-Rig ($done -and (Invoke-QuickApply $spare)) "$($spare.Name): Follower applied with 600,000 tracks of its own"
    $written = Wait-RigUntil { (Get-Finished $spare).Count -ge 1 } 180
    $fullMs = [int]$watch.ElapsedMilliseconds
    Assert-Rig $written "T42: the backup of every playlist before following was written ($fullMs ms after Apply)"
    Assert-Rig ($fullMs -ge 1500) "T42: a whole backup takes long enough here for the cases below to be reached ($fullMs ms, at least 1500 ms needed)"
    Assert-Rig (Wait-RigUntil { (Get-Status $spare) -like $say.Connected } 60) "$($spare.Name) follows: '$(Get-Status $spare)'"
    $before = Get-Finished $spare
    $watch.Restart()
    Assert-Rig (Set-QuickRole $spare $roleOff) "$($spare.Name): Off applied"
    Assert-Rig (Set-QuickRole $spare $roleFollower) "$($spare.Name): Follower applied again, which saves everything again"
    $started = Wait-RigUntil { (Get-Writing $spare).Count -ge 1 } 10
    Assert-Rig $started "T42: the new backup started ($([int]$watch.ElapsedMilliseconds) ms)"
    Assert-Rig (Set-QuickRole $spare $roleOff) "$($spare.Name): Off applied while that backup is written"
    Assert-Rig (Set-QuickRole $spare $roleFollower) "$($spare.Name): Follower applied once more; its backup has to wait for the one being written"
    Start-Sleep -Milliseconds 700
    Assert-Rig (Set-QuickRole $spare $roleOff) "$($spare.Name): Off applied before the waiting backup could start"
    $switchMs = [int]$watch.ElapsedMilliseconds
    $stillWriting = (Get-Writing $spare).Count -ge 1
    Assert-Rig $stillWriting "T42: the first backup was still being written when the second follower stopped ($switchMs ms after the first Off; a whole backup took $fullMs ms)"
    $quiet = Wait-RigUntil { (Get-Writing $spare).Count -eq 0 } 180
    Start-Sleep -Seconds 2
    $new = @((Get-Finished $spare) | Where-Object { $before -notcontains $_ })
    Assert-Rig ($quiet -and $new.Count -eq 1) "T42: only the backup that had started was written; the waiting one was not ($($new.Count) new: $($new -join ', '))"
    $skipped = Get-LineCount $spare $say.LogBackupSkipped
    Assert-Rig ($skipped -eq 1) "T42: the console says once that a waiting backup was not saved because its follower had stopped ($skipped)"
    Assert-Rig (Close-UnisonPage $spare) "$($spare.Name): the page closes"
    $control = Stop-Rig $spare
    Assert-Rig $control.Clean "$($spare.Name) closes cleanly with no backup running ($($control.Milliseconds) ms)"
    Assert-Rig ((Start-Rig $spare 120) -ge 0) "$($spare.Name) started again"
    $before = Get-Finished $spare
    Assert-Rig (Open-UnisonPage $spare) "$($spare.Name): the page opens"
    Assert-Rig (Set-QuickRole $spare $roleFollower) "$($spare.Name): Follower applied, a backup of everything starts"
    $started = Wait-RigUntil { (Get-Writing $spare).Count -ge 1 } 10
    Assert-Rig $started 'T42: the backup is being written'
    [void](Invoke-RigButton $spare $titlePage 'Cancel')
    $cut = Stop-Rig $spare
    Assert-Rig $cut.Clean "T42: $($spare.Name) closes cleanly in the middle of writing a backup ($($cut.Milliseconds) ms; $($control.Milliseconds) ms with none running; a whole backup takes $fullMs ms)"
    Assert-Rig ($cut.Milliseconds -lt $control.Milliseconds + $fullMs) "T42: the close did not wait for the whole backup ($($cut.Milliseconds) ms against $($control.Milliseconds) + $fullMs ms)"
    $newAfterCut = @((Get-Finished $spare) | Where-Object { $before -notcontains $_ })
    $leftAfterCut = Get-Writing $spare
    Note "T42: after the close: $($newAfterCut.Count) new complete backups, half-written folders: $(if ($leftAfterCut.Count) { $leftAfterCut -join ', ' } else { 'none' })"
    Assert-Rig ($newAfterCut.Count -eq 0) "T42: the backup cut off by the close was aborted, not finished ($($newAfterCut -join ', '))"
    Assert-Rig ((Start-Rig $spare 120) -ge 0) "$($spare.Name) started after the close"
    $again = Wait-RigUntil { @((Get-Finished $spare) | Where-Object { $before -notcontains $_ }).Count -ge 1 } 180
    Assert-Rig $again 'T42: after the restart the follower saves its backup of everything again, since the cut one did not count'
    Assert-Rig (Wait-RigUntil { (Get-Writing $spare).Count -eq 0 } 60) "T42: no half-written backup folder is left ($((Get-Writing $spare) -join ', '))"
    $stopped = Stop-Rig $spare
    Assert-Rig $stopped.Clean "$($spare.Name) closes cleanly ($($stopped.Milliseconds) ms)"
    Assert-NoCrash $spare

    Write-Rig '---- T39: a name added to the ignore list of the running leader: followers keep their copy as an ordinary playlist'
    $status = Set-LeaderText $leader $idIgnore "$defaultIgnore`r`nSoul" 'ignore list with Soul added' $port
    Note "leader with Soul ignored: '$status'"
    foreach ($follower in $followers) {
        Assert-List $follower 'Soul' (Tracks 'Soul' (1..3)) 'T39: Soul, which the leader no longer shares, stays here with its tracks as an ordinary playlist' 30 'own'
        $follower.Own = @(@($follower.Own) + @(Find-Lists $follower 'Soul' 'own'))
        Assert-Rig ((Find-Backups $follower $reason.Deleting).Count -eq 0) "T39: $($follower.Name): nothing was deleted, so nothing was saved before deleting"
        Assert-NoCopies $follower 'Soul is there once and nothing else was made'
        Assert-InStep $follower 'Rock' 'the other mirrors stay'
    }
    Assert-List $leader 'Soul' (Tracks 'Soul' (1..3)) 'T39: the leader itself keeps its ignored Soul untouched' 20 'own'
    $status = Set-LeaderText $leader $idIgnore $defaultIgnore 'ignore list back to its defaults' $port
    foreach ($follower in $followers) { Assert-InStep $follower 'Soul' 'T39: once the leader shares Soul again it is mirrored again' 30 }

    Write-Rig '---- T39: a name added to the ignore list of a running follower'
    $rockBefore = @{}
    foreach ($follower in $followers) {
        Set-FollowerText $follower $idIgnore "$defaultIgnore`r`nRock" 'ignore list with Rock added'
        $rockBefore[$follower.Name] = Get-List $follower 'Rock' 'mirror'
    }
    Add-Items $leader (Find-Index $leader 'Rock') (Tracks 'Rock' 6)
    Add-Items $leader (Find-Index $leader 'Jazz') (Tracks 'Jazz' 5)
    foreach ($follower in $followers) { Assert-InStep $follower 'Jazz' 'Jazz, not ignored, took the leader''s new track' }
    Start-Sleep -Seconds 4
    foreach ($follower in $followers) {
        $was = $rockBefore[$follower.Name]
        $now = Get-List $follower 'Rock' 'mirror'
        $same = $null -ne $was -and $null -ne $now -and (($now.Paths -join '|') -ceq ($was.Paths -join '|')) -and $now.Tag -ceq $was.Tag
        Assert-Rig $same "T39: $($follower.Name): its ignored Rock mirror is not touched by the leader's update, tag included ($(if ($now) { Short $now.Paths } else { 'missing' }))"
        Assert-NoCopies $follower 'nothing was copied'
    }
    foreach ($follower in $followers) {
        Set-FollowerText $follower $idIgnore $defaultIgnore 'ignore list back to its defaults'
        Assert-InStep $follower 'Rock' 'T39: Rock is updated again once it is no longer ignored'
    }

    Write-Rig '---- T41: a mirror locked by another component is left alone and taken up again when it is unlocked'
    foreach ($follower in $followers) {
        $answer = (Invoke-Driver $follower 'probelock' @("$(Find-Index $follower 'Locked' 'mirror')", 'Gaps lock'))[0]
        Assert-Rig ($answer -eq 'installed') "$($follower.Name): another component's lock on the Locked mirror ($answer)"
    }
    Add-Items $leader (Find-Index $leader 'Locked') (Tracks 'Locked' 5)
    Start-Sleep -Seconds 8
    foreach ($follower in $followers) {
        $list = Get-List $follower 'Locked' 'mirror'
        Assert-Rig ($null -ne $list -and (($list.Paths -join '|') -ceq ((Tracks 'Locked' (1..4)) -join '|'))) "T41: $($follower.Name): the locked mirror is left as it was ($(if ($list) { Short $list.Paths } else { 'missing' }))"
        $said = Get-LineCount $follower ($say.LogLocked -f 'Locked')
        Assert-Rig ($said -eq 1) "T41: $($follower.Name): the console says once that Locked is locked ($said)"
    }
    foreach ($follower in $followers) {
        $answer = (Invoke-Driver $follower 'probeunlock' @("$(Find-Index $follower 'Locked' 'mirror')"))[0]
        Assert-Rig ($answer -like "removed`t*" -and $answer -ne "removed`t0") "$($follower.Name): the lock was taken off ($($answer -replace "`t", ' '))"
    }
    foreach ($follower in $followers) { Assert-InStep $follower 'Locked' 'T41: once unlocked, the mirror takes the change the leader made meanwhile' }

    Write-Rig '---- T40: Sync now reconnects and checks every mirror again'
    $syncTags = @{}
    $locked = @{}
    foreach ($follower in $followers) {
        $syncTags[$follower.Name] = (Get-List $follower 'Sync' 'mirror').Tag
        $answer = (Invoke-Driver $follower 'probelock' @("$(Find-Index $follower 'Sync' 'mirror')", 'Gaps lock'))[0]
        $locked[$follower.Name] = $answer -eq 'installed'
        try {
            [void](Invoke-Driver $follower 'removeitems' @("$(Find-Index $follower 'Sync' 'mirror')", '0', '1'))
        } catch {
            Note "$($follower.Name): removing a track from the locked Sync mirror was refused: $($_.Exception.Message)"
            $locked[$follower.Name] = $false
        }
        Assert-Rig $locked[$follower.Name] "$($follower.Name): the first track of the Sync mirror removed while another component locks it, so the follower does not look at the edit"
    }
    Start-Sleep -Seconds 3
    foreach ($follower in $followers) { [void](Invoke-Driver $follower 'probeunlock' @("$(Find-Index $follower 'Sync' 'mirror')")) }
    Start-Sleep -Seconds 4
    foreach ($follower in $followers) {
        $list = Get-List $follower 'Sync' 'mirror'
        $untouched = $null -ne $list -and $list.Tag -ceq $syncTags[$follower.Name] -and (($list.Paths -join '|') -ceq ((Tracks 'Sync' 2, 3, 4) -join '|'))
        Assert-Rig $untouched "T40: $($follower.Name): after the unlock, with nothing new from the leader, the edit is still there and not yet looked at (tag unchanged; $(if ($list) { Short $list.Paths } else { 'missing' }))"
    }
    $leaderConnects = @{}
    foreach ($follower in $followers) { $leaderConnects[$follower.Name] = Get-LineCount $leader ($say.LogFollower -f $follower.Label) }
    foreach ($follower in $followers) {
        $connects = Get-LineCount $follower $say.LogConnected
        Assert-Rig (Open-UnisonPage $follower) "$($follower.Name): the page opens"
        Assert-Rig (Push-PageButton $follower $idSyncNow) "$($follower.Name): Sync now pressed"
        $again = Wait-RigUntil { (Get-LineCount $follower $say.LogConnected) -gt $connects } 30
        Assert-Rig $again "T40: $($follower.Name): Sync now dropped the connection and connected again ($(Get-LineCount $follower $say.LogConnected) connect lines, $connects before)"
        Assert-Rig (Wait-RigUntil { (Get-Status $follower) -like $say.Connected } 20) "T40: $($follower.Name): the page shows it connected again: '$(Get-Status $follower)'"
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
    }
    foreach ($follower in $followers) {
        $count = Get-LineCount $leader ($say.LogFollower -f $follower.Label)
        Assert-Rig ($count -gt $leaderConnects[$follower.Name]) "T40: the leader saw $($follower.Label) connect again after Sync now ($count, $($leaderConnects[$follower.Name]) before)"
        $handled = Wait-RigUntil { $list = Get-List $follower 'Sync' 'mirror'; $null -ne $list -and $list.Tag -cne $syncTags[$follower.Name] } 15
        $list = Get-List $follower 'Sync' 'mirror'
        Assert-Rig ($handled -and (($list.Paths -join '|') -ceq ((Tracks 'Sync' 2, 3, 4) -join '|'))) "T40: $($follower.Name): Sync now found the edit made while it was not looking and kept the removal in the mirror, as the removing option says (tag rewritten; $(if ($list) { Short $list.Paths } else { 'missing' }))"
        Assert-NoCopies $follower 'Sync now made no local copy'
    }
    Add-Items $leader (Find-Index $leader 'Sync') (Tracks 'Sync' 5)
    foreach ($follower in $followers) { Assert-List $follower 'Sync' (Tracks 'Sync' 2, 3, 4, 5) 'T40: the leader''s next track arrives and the track removed here stays out' }

    Write-Rig '---- T45: changes from the leader while another component''s modal box is open on the followers'
    foreach ($follower in $followers) { [void](Invoke-Driver $follower 'modalbox' @('10000', 'scoped')) }
    Start-Sleep -Seconds 1
    foreach ($follower in $followers) { Assert-Rig ((Get-ModalDepth $follower) -eq 1) "$($follower.Name): a modal box with modal_dialog_scope is open" }
    [void](Add-Playlist $leader 'Modal new' (Tracks 'Modal' (1..3)))
    Add-Items $leader (Find-Index $leader 'Pop') (Tracks 'Pop' 4)
    [void](Invoke-Driver $leader 'removeitems' @("$(Find-Index $leader 'Folk')", '0', '1'))
    $during = @{}
    foreach ($follower in $followers) { $during[$follower.Name] = $false }
    $open = [Diagnostics.Stopwatch]::StartNew()
    while ($open.Elapsed.TotalSeconds -lt 12) {
        $anyOpen = $false
        foreach ($follower in $followers) {
            if ((Get-ModalDepth $follower) -ne 1) { continue }
            $anyOpen = $true
            $list = Get-List $follower 'Modal new' 'mirror'
            if ($list -and $list.Paths.Count -eq 3) { $during[$follower.Name] = $true }
        }
        if (-not $anyOpen) { break }
        Start-Sleep -Milliseconds 500
    }
    $closed = Wait-RigUntil { @($followers | Where-Object { (Get-ModalDepth $_) -ne 0 }).Count -eq 0 } 15
    Assert-Rig $closed 'the modal boxes closed'
    $closedAt = [Diagnostics.Stopwatch]::StartNew()
    foreach ($follower in $followers) {
        Note "T45: $($follower.Name): the new playlist $(if ($during[$follower.Name]) { 'was mirrored while the box was open' } else { 'was not mirrored while the box was open' }); either is allowed, it must be there once the box is closed"
        Assert-InStep $follower 'Modal new' 'T45: the playlist the leader made while the box was open is mirrored'
        Assert-InStep $follower 'Pop' 'T45: the track the leader added while the box was open is there'
        Assert-InStep $follower 'Folk' 'T45: the track the leader removed while the box was open is gone'
        $twice = @((Get-Lists $follower) | Where-Object { $_.Name -ceq 'Modal new' }).Count
        Assert-Rig ($twice -eq 1) "T45: $($follower.Name): Modal new exists once ($twice)"
        Assert-NoCopies $follower 'T45: nothing was lost or copied'
    }
    Note "T45: both followers were in step $([math]::Round($closedAt.Elapsed.TotalSeconds, 1)) s after the boxes closed (checks included)"

    Write-Rig '---- T40, T41: reading the tags of new tracks, on and off, and a path that is not file://'
    $http = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, $httpPort)
    $http.Start()
    $hits = 0
    try {
        Set-FollowerTags $two $false
        $entries = @($files['Wav A'] | ForEach-Object { "0`tfile://$_" }) + @("0`t$streamPath")
        $index = (Invoke-Driver $leader 'create' @('Wav A'))[0]
        [void](Invoke-Driver $leader 'additems' (@($index, 'end') + $entries))
        $watch = [Diagnostics.Stopwatch]::StartNew()
        Assert-InStep $one 'Wav A' 'Wav A arrived' 30
        $read = Wait-RigUntil { (Get-KnownCount (Get-Lengths $one 'Wav A')) -ge 10 } 30
        $values = Get-Lengths $one 'Wav A'
        Assert-Rig ($read -and $values.Count -eq 11 -and (Get-KnownCount $values[0..9]) -eq 10) "T41: $($one.Name), tag reading on: the 10 new WAV tracks show their length after they were read ($(Get-KnownCount $values) of $($values.Count) known, $([math]::Round($watch.Elapsed.TotalSeconds, 1)) s after the leader added them)"
        Assert-Rig ($values.Count -eq 11 -and $values[10] -eq '') "T41: $($one.Name): the http:// entry is left alone, no length read ('$(if ($values.Count -eq 11) { $values[10] })')"
        Assert-InStep $two 'Wav A' 'Wav A arrived' 30
        Start-Sleep -Seconds 10
        $values = Get-Lengths $two 'Wav A'
        Assert-Rig ($values.Count -eq 11 -and (Get-KnownCount $values) -eq 0) "T40: $($two.Name), tag reading off: 10 s after Wav A arrived its tracks are still unread ($(Get-KnownCount $values) of $($values.Count) known)"

        Set-FollowerTags $one $false
        Set-FollowerTags $two $true
        $listFile = Join-Path $Out 'gaps-wav-b.txt'
        [IO.File]::WriteAllLines($listFile, [string[]]@($files['Wav B'] | ForEach-Object { "file://$_" }), (New-Object Text.UTF8Encoding $false))
        $index = (Invoke-Driver $leader 'create' @('Wav B'))[0]
        [void](Invoke-Driver $leader 'additemsfile' @($index, 'end', $listFile) 60)
        Remove-Item $listFile -Force
        $watch.Restart()
        Assert-InStep $two 'Wav B' 'Wav B with 1200 tracks arrived' 60
        $arrived = [math]::Round($watch.Elapsed.TotalSeconds, 1)
        $read = Wait-RigUntil { (Get-KnownCount (Get-Lengths $two 'Wav B')) -ge 1200 } 120
        $known = Get-KnownCount (Get-Lengths $two 'Wav B')
        Assert-Rig $read "T41: $($two.Name), tag reading switched on: all 1200 new tracks were read ($known known; mirrored after $arrived s, all read after $([math]::Round($watch.Elapsed.TotalSeconds, 1)) s)"
        $first = Get-LineCount $two ($say.LogTags -f 500, 700)
        $second = Get-LineCount $two ($say.LogTags -f 500, 200)
        $third = Get-LineCount $two ($say.LogTags -f 200, 0)
        Assert-Rig ($first -eq 1 -and $second -eq 1 -and $third -eq 1) "T41: $($two.Name): the tracks were read in batches of 500, one batch at a time (verbose lines: 500 with 700 waiting $first, 500 with 200 waiting $second, 200 with 0 waiting $third)"
        $values = Get-Lengths $two 'Wav A'
        Note "T41: $($two.Name): Wav A, filled while tag reading was off, has $(Get-KnownCount $values) of $($values.Count) tracks read after it was switched on (only new tracks are queued)"
        Assert-InStep $one 'Wav B' 'Wav B with 1200 tracks arrived' 60
        Start-Sleep -Seconds 10
        $values = Get-Lengths $one 'Wav B'
        Assert-Rig ($values.Count -eq 1200 -and (Get-KnownCount $values) -eq 0) "T40: $($one.Name), tag reading off: 10 s after Wav B arrived its tracks are still unread ($(Get-KnownCount $values) of $($values.Count) known)"
        while ($http.Pending()) {
            $client = $http.AcceptTcpClient()
            $hits++
            $client.Close()
        }
        Assert-Rig ($hits -eq 0) "T41: nothing connected to ${streamPath}: the stream entry was not read on either follower ($hits connections)"
    } finally {
        $http.Stop()
    }

    Write-Rig '---- T43 and T35: changes made by the follower itself, then the leader away for 100 s'
    [void](Get-ConsoleLines $one -Clear)
    [void](Add-Playlist $leader 'Autosave new' (Tracks 'Autosave' (1..3)))
    foreach ($follower in $followers) { Assert-InStep $follower 'Autosave new' 'a new playlist of the leader arrived' }
    $bluesTag = (Get-List $one 'Blues' 'mirror').Tag
    [void](Invoke-Driver $one 'removeitems' @("$(Find-Index $one 'Blues' 'mirror')", '1', '1'))
    Assert-List $one 'Blues' (Tracks 'Blues' 1, 3) 'a track removed here is kept out of Blues'
    $rewritten = Wait-RigUntil { (Get-List $one 'Blues' 'mirror').Tag -cne $bluesTag } 10
    Assert-Rig $rewritten "$($one.Name): the kept removal was written into the Blues mirror's tag"
    $lastChange = [Diagnostics.Stopwatch]::StartNew()
    Set-RigDiscovery $leader $movedDiscovery
    Assert-Rig ((Get-RigSetting $leader $discoverySetting) -eq "$movedDiscovery") "leader: its discovery port is set to $movedDiscovery"
    $stopped = Stop-Rig $leader
    Assert-Rig $stopped.Clean "leader closes cleanly ($($stopped.Milliseconds) ms)"
    $gone = [Diagnostics.Stopwatch]::StartNew()
    $attempts = New-Object System.Collections.Generic.List[object]
    $queries = New-Object System.Collections.Generic.List[double]
    $nonces = New-Object 'System.Collections.Generic.HashSet[string]'
    $datagrams = 0
    $killAt = -1.0
    $listener = $null
    $udp = $null
    try {
        $listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Any, $port)
        $listener.Start()
        $udp = New-Object Net.Sockets.UdpClient
        $udp.Client.SetSocketOption([Net.Sockets.SocketOptionLevel]::Socket, [Net.Sockets.SocketOptionName]::ReuseAddress, $true)
        $udp.Client.Bind((New-Object Net.IPEndPoint([Net.IPAddress]::Any, $firstDiscovery)))
        Note "T35: listening in the leader's place on TCP $port and UDP $firstDiscovery from $([math]::Round($gone.Elapsed.TotalSeconds, 1)) s"
        while ($gone.Elapsed.TotalSeconds -lt 100) {
            while ($listener.Pending()) {
                $client = $listener.AcceptTcpClient()
                $attempts.Add([pscustomobject]@{ Seconds = $gone.Elapsed.TotalSeconds; To = $client.Client.LocalEndPoint.Address.ToString() })
                $client.Close()
            }
            while ($udp.Available -gt 0) {
                $from = New-Object Net.IPEndPoint([Net.IPAddress]::Any, 0)
                $data = $udp.Receive([ref]$from)
                $datagrams++
                if ($data.Length -eq 14 -and [Text.Encoding]::ASCII.GetString($data, 0, 4) -eq 'FUNI' -and $data[4] -eq 1) {
                    if ($nonces.Add([BitConverter]::ToString($data, 6, 8))) { $queries.Add($gone.Elapsed.TotalSeconds) }
                }
            }
            if ($killAt -lt 0 -and $gone.Elapsed.TotalSeconds -ge 75 -and $lastChange.Elapsed.TotalSeconds -ge 70) {
                $killAt = $gone.Elapsed.TotalSeconds
                Write-Rig "  T43: $($one.Name) is killed $([int]$lastChange.Elapsed.TotalSeconds) s after its last change, with its leader away"
                $saves = Get-LineCount $one $say.LogAutosaved
                Assert-Rig ($saves -ge 1) "T43: $($one.Name): autosave saved configuration and playlists after the follower's own changes ($saves saves since them, delay 1 minute)"
                $beforeKill = Get-Lists $one
                Stop-RigHard $one
                Assert-Rig ((Start-Rig $one 90) -ge 0) "$($one.Name) started after the kill"
                Start-Sleep -Seconds 3
                $afterKill = Get-Lists $one
                foreach ($name in @('Autosave new', 'Blues')) {
                    $was = @($beforeKill | Where-Object { $_.Name -ceq $name -and $_.Mirror })
                    $now = @($afterKill | Where-Object { $_.Name -ceq $name -and $_.Mirror })
                    $same = $was.Count -eq 1 -and $now.Count -eq 1 -and $was[0].Tag -ceq $now[0].Tag -and (($was[0].Paths -join '|') -ceq ($now[0].Paths -join '|'))
                    Assert-Rig $same "T43: $($one.Name): after the kill, with no leader to repair it, $name is the same mirror with the same tracks and tag ($(if ($now.Count -eq 1) { Short $now[0].Paths } else { "$($now.Count) mirrors" }))"
                }
                Assert-NoCopies $one 'T43: after the kill no local copy appeared'
            }
            Start-Sleep -Milliseconds 50
        }
    } finally {
        if ($listener) { $listener.Stop() }
        if ($udp) { $udp.Close() }
    }
    if ($killAt -lt 0) { $killAt = 1000000.0 }
    Note "T35: $($attempts.Count) TCP connections and $datagrams discovery datagrams ($($queries.Count) queries) arrived in the leader's place"
    Test-Schedule $one.Name ([double[]]@($attempts | Where-Object { $_.To -eq '127.0.0.1' -and $_.Seconds -lt $killAt } | ForEach-Object { $_.Seconds }))
    Test-Schedule $two.Name ([double[]]@($attempts | Where-Object { $_.To -eq '127.0.0.2' } | ForEach-Object { $_.Seconds }))
    $strays = @($attempts | Where-Object { $_.To -ne '127.0.0.1' -and $_.To -ne '127.0.0.2' })
    Assert-Rig ($strays.Count -eq 0) "T35: every TCP try went to a follower's last address ($(@($strays | ForEach-Object { $_.To }) -join ', '))"
    $settled = @($queries | Where-Object { $_ -ge 40 -and $_ -lt $killAt })
    Note "T35: discovery queries at $(@($queries | ForEach-Object { [math]::Round($_, 1) }) -join ', ') s"
    Assert-Rig ($settled.Count -ge 1 -and $settled.Count -le 4) "T35: from 40 s to $([math]::Round([math]::Min($killAt, 100), 1)) s the two followers sent $($settled.Count) discovery queries, at most one each per 30 s"
    $times = [double[]]@($attempts | ForEach-Object { $_.Seconds })
    $unexplained = @($settled | Where-Object { $q = $_; @($times | Where-Object { $_ -le $q + 1 -and $_ -ge $q - 6 }).Count -eq 0 })
    Assert-Rig ($unexplained.Count -eq 0) "T35: each discovery query came right after a TCP try of the last address, which comes first ($($unexplained.Count) did not)"

    Write-Rig '---- T35: the leader is back; the followers find it by themselves'
    $connectsOne = Get-LineCount $one $say.LogConnected
    $connectsTwo = Get-LineCount $two $say.LogConnected
    $started = Start-Rig $leader 90
    Assert-Rig ($started -ge 0) "leader started again, discovery port $movedDiscovery ($started ms)"
    $back = [Diagnostics.Stopwatch]::StartNew()
    $found = @{}
    while ($back.Elapsed.TotalSeconds -lt 45 -and $found.Count -lt 2) {
        if (-not $found.ContainsKey('one') -and (Get-LineCount $one $say.LogConnected) -gt $connectsOne) { $found['one'] = [math]::Round($back.Elapsed.TotalSeconds, 1) }
        if (-not $found.ContainsKey('two') -and (Get-LineCount $two $say.LogConnected) -gt $connectsTwo) { $found['two'] = [math]::Round($back.Elapsed.TotalSeconds, 1) }
        Start-Sleep -Milliseconds 500
    }
    Assert-Rig ($found.ContainsKey('two') -and $found['two'] -le 40) "T35: $($two.Name), retrying every 30 s, reconnected by itself $(if ($found.ContainsKey('two')) { "$($found['two']) s" } else { 'not within 45 s' }) after the leader was back (plan 12: within about 30 s)"
    Assert-Rig ($found.ContainsKey('one') -and $found['one'] -le 40) "T35: $($one.Name), started again during the outage, reconnected by itself $(if ($found.ContainsKey('one')) { "$($found['one']) s" } else { 'not within 45 s' }) after the leader was back"
    foreach ($follower in $followers) { Assert-InStep $follower 'Autosave new' 'in step after the reconnect' }
    Assert-InStep $two 'Blues' 'in step after the reconnect'
    Assert-List $one 'Blues' (Tracks 'Blues' 1, 3) 'T43: the removal kept before the kill is still kept after the reconnect'
    Assert-Options $one 'after a kill, the autosave having saved the settings,'

    Write-Rig '---- T36: a follower without the network key is refused and tries again only every 30 s'
    Assert-Rig (Open-UnisonPage $one) "$($one.Name): the page opens"
    Assert-Rig ((Set-PageText $one $idKey $networkKey) -and (Push-RigApply $one)) "$($one.Name): the network key applied before the leader has it (it refuses that leader's proof until then; the leader logs no key refusal for it)"
    Assert-Rig (Close-UnisonPage $one) "$($one.Name): the page closes"
    Assert-Rig (Set-RigSetting $leader $verboseSetting '1') 'leader: the verbose log switch is on, which notes every refusal (the console line comes once a minute)'
    $leaderLines = (Get-ConsoleLines $leader).Count
    $keyWatch = [Diagnostics.Stopwatch]::StartNew()
    [void](Set-LeaderText $leader $idKey $networkKey 'the network key' $port)
    $refusals = New-Object System.Collections.Generic.List[double]
    while ($keyWatch.Elapsed.TotalSeconds -lt 72) {
        $lines = Get-ConsoleLines $leader
        for ($i = $leaderLines; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -like $say.LogKeyMissing) { $refusals.Add($keyWatch.Elapsed.TotalSeconds) }
        }
        $leaderLines = $lines.Count
        Start-Sleep -Milliseconds 700
    }
    $gaps = @(for ($i = 1; $i -lt $refusals.Count; $i++) { $refusals[$i] - $refusals[$i - 1] })
    Note "T36: the leader refused $($two.Name) at $(@($refusals | ForEach-Object { [math]::Round($_, 1) }) -join ', ') s after the key was applied"
    Assert-Rig ($refusals.Count -ge 2 -and $refusals.Count -le 3) "T36: in 72 s the leader refused the follower without the key $($refusals.Count) times (expected 3: at once, then every 30 s)"
    Assert-Rig ($gaps.Count -ge 1 -and @($gaps | Where-Object { $_ -lt 27 -or $_ -gt 37 }).Count -eq 0) "T36: the refused follower tried again only every 30 s (gaps $(@($gaps | ForEach-Object { [math]::Round($_, 1) }) -join ', ') s)"
    Assert-Rig (Open-UnisonPage $two) "$($two.Name): the page opens"
    $status = Get-Status $two
    Assert-Rig ($status -like $say.KeyRefusedRetry) "T36: $($two.Name) shows the refusal and the 30 s retry: '$status'"
    Assert-Rig (Close-UnisonPage $two) "$($two.Name): the page closes"
    Wait-Follows $one
    Set-FollowerText $two $idKey $networkKey 'the network key'
    Note 'T36: a protocol version mismatch (REFUSED 1, the page showing both versions) cannot be made in a rig: it needs a second build that speaks another protocol version; net and core tests cover the session part'

    Write-Rig '---- T40: the discovery port, changed on every PC, still finds the leader by search'
    Assert-Rig (Open-UnisonPage $two) "$($two.Name): the page opens"
    $result = Get-SearchResult $two
    Assert-Rig ($result -like $say.SearchNone) "T40: with discovery port $firstDiscovery on $($two.Name) and $movedDiscovery on the leader, a search finds nothing: '$result'"
    Assert-Rig (Close-UnisonPage $two) "$($two.Name): the page closes"
    foreach ($follower in $followers) {
        Set-RigDiscovery $follower $movedDiscovery
        Assert-Rig ((Get-RigSetting $follower $discoverySetting) -eq "$movedDiscovery") "$($follower.Name): discovery port set to $movedDiscovery"
        $stopped = Stop-Rig $follower
        Assert-Rig $stopped.Clean "$($follower.Name) closes cleanly ($($stopped.Milliseconds) ms)"
        Assert-Rig ((Start-Rig $follower 90) -ge 0) "$($follower.Name) started again"
        Assert-Options $follower 'after a clean restart'
        Wait-Follows $follower
        Assert-Rig (Open-UnisonPage $follower) "$($follower.Name): the page opens"
        $result = Get-SearchResult $follower
        Assert-Rig ($result -like $say.SearchOne) "T40: with discovery port $movedDiscovery on both, $($follower.Name)'s search finds the leader: '$result'"
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
    }
    $status = Set-LeaderText $leader $idPort "$movedPort" "TCP port $movedPort" $movedPort
    foreach ($follower in $followers) {
        Assert-Rig (Open-UnisonPage $follower) "$($follower.Name): the page opens"
        $moved = Wait-RigUntil { (Get-PageText $follower $idAddress) -like "*:$movedPort" -and (Get-Status $follower) -like $say.Connected } 60
        Assert-Rig $moved "T40: $($follower.Name) found the leader on its new TCP port by a search on discovery port $movedDiscovery ('$(Get-PageText $follower $idAddress)', '$(Get-Status $follower)')"
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
    }
    Add-Items $leader (Find-Index $leader 'Pop') (Tracks 'Pop' 5)
    foreach ($follower in $followers) { Assert-InStep $follower 'Pop' 'T40: updates arrive from the leader on its new port' }

    Write-Rig '---- T40: the mirror options restored after the restart are the ones in effect: adding a track splits the mirror off'
    $mine = 'file://D:\Music\Gaps\Mine\added here.flac'
    foreach ($follower in $followers) {
        $leaderJazz = [string[]]@((Get-List $leader 'Jazz').Paths)
        Add-Items $follower (Find-Index $follower 'Jazz' 'mirror') @($mine)
        $split = Wait-RigUntil { @((Get-Lists $follower) | Where-Object { $_.Name -ceq 'Jazz (local)' -and -not $_.Mirror }).Count -eq 1 } 15
        $copy = @((Get-Lists $follower) | Where-Object { $_.Name -ceq 'Jazz (local)' -and -not $_.Mirror })
        $wanted = (@($leaderJazz) + @($mine)) -join '|'
        Assert-Rig ($split -and $copy.Count -eq 1 -and (($copy[0].Paths -join '|') -ceq $wanted)) "T40: $($follower.Name): with adding switched off before the restart, the added track split Jazz off as Jazz (local) ($(if ($copy.Count -eq 1) { Short $copy[0].Paths } else { "$($copy.Count) copies" }))"
        Assert-List $follower 'Jazz' $leaderJazz 'and the Jazz mirror is the leader''s again'
        $follower.Own = @(@($follower.Own) + $copy)
        Assert-NoCopies $follower 'Jazz (local) is the only playlist added'
    }

    Write-Rig '---- not testable in a rig'
    Note 'T44: the leader''s 30 s retry after foobar2000 refuses an id write is not reachable: playlist_set_property fails only when the playlist index no longer exists, which a rig cannot arrange between the scan and the write'
    Note 'T43: "no save is started during shutdown" leaves nothing a rig can see; the closes above are clean and quick'
    Note 'T46: the hand-over tokens are exercised here by role switches with a backup queued, Sync now, a close during a backup and a kill with the role running; each close is checked for a clean exit and no crash report'

    Write-Rig '---- closing'
    Close-Rigs @($leader, $one, $two)
} catch {
    Assert-Rig $false "gaps stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'gaps-stopped.png')
} finally {
    Remove-Item $music -Recurse -Force -ErrorAction SilentlyContinue
    Complete-RigRun $Out
}

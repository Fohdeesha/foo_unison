#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$propertyA = '7BE79936-C23C-436A-A0AC-4A34D72588D3'
$propertyB = '067D54F6-5A30-4E38-BF64-FEEBCB0EBE29'

function Find-Playlist($rig, $name, $guids) {
    $lines = Invoke-Driver $rig 'list' $guids
    $found = $null
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $parts = $lines[$i] -split "`t"
        if ($parts[0] -eq 'P' -and $parts[2] -eq $name) {
            $properties = @{}
            for ($j = $i + 1; $j -lt $lines.Count -and $lines[$j].StartsWith("X`t"); $j++) {
                $x = $lines[$j] -split "`t"
                $properties[$x[1]] = $x[2]
            }
            $found = [pscustomobject]@{ Index = [int]$parts[1]; Count = [int]$parts[3]; Flags = $parts[4]; Properties = $properties }
            break
        }
    }
    return $found
}

function Test-Properties($rig, $isV2) {
    Write-Rig "  -- properties, save and kill ($($rig.Name))"
    $index = (Invoke-Driver $rig 'create' @('prop-test'))[0]
    [void](Invoke-Driver $rig 'additems' @($index, 'end', "0`tfile://C:\no such folder\a.flac", "0`tfile://C:\no such folder\b.flac", "3`tfile://C:\no such folder\c.cue"))
    if ($isV2) { Start-Sleep -Seconds 3 } else { [void](Invoke-Driver $rig 'saveconfig') }

    [void](Invoke-Driver $rig 'events' @('on'))
    [void](Invoke-Driver $rig 'setprop' @($index, $propertyA, 'aabbcc'))
    $events = Invoke-Driver $rig 'events'
    Assert-Rig ($events.Count -eq 0) "$($rig.Name): writing a playlist property fires no playlist callback ($($events.Count): $($events -join '; '))"
    [void](Invoke-Driver $rig 'events' @('off'))

    if ($isV2) {
        Start-Sleep -Seconds 3
    } else {
        $saved = Invoke-Driver $rig 'saveconfig'
        Assert-Rig ((Get-Field $saved 'returned') -eq '1') "$($rig.Name): main_saveconfig saves after a change of a property alone ($($saved -join ' ' -replace "`t", ' '))"
    }
    Assert-Rig ((Restart-Killed $rig) -ge 0) 'restarted after a kill'
    $after = Find-Playlist $rig 'prop-test' @($propertyA, $propertyB)
    Assert-Rig ($null -ne $after -and $after.Count -eq 3) 'the playlist and its 3 entries survived the kill'
    $kept = ($null -ne $after -and $after.Properties[$propertyA] -eq 'aabbcc')
    Assert-Rig $kept "$($rig.Name): a property written to an otherwise unchanged playlist survived the kill, $(if ($isV2) { 'saved by foobar2000 itself' } else { 'saved by main_saveconfig' })"

    if (-not $isV2 -and $null -ne $after) {
        [void](Invoke-Driver $rig 'setprop' @("$($after.Index)", $propertyB, 'ddeeff'))
        Assert-Rig ((Restart-Killed $rig) -ge 0) 'restarted after a second kill'
        $control = Find-Playlist $rig 'prop-test' @($propertyA, $propertyB)
        $lost = ($null -ne $control -and -not $control.Properties.ContainsKey($propertyB))
        Assert-Rig $lost "$($rig.Name): a property written with no save after it is lost by a kill, so it was the save that kept the other one"
    }
}

function Test-Duplicate($rig) {
    Write-Rig "  -- duplicate and recycler ($($rig.Name))"
    $source = Find-Playlist $rig 'prop-test' @($propertyA)
    if ($null -eq $source) { Assert-Rig $false 'prop-test is there for the duplicate check'; return }
    $made = Invoke-Driver $rig 'duplicate' @("$($source.Index)", 'prop-copy')
    $copy = Find-Playlist $rig 'prop-copy' @($propertyA)
    Assert-Rig ($null -ne $copy -and $copy.Count -eq 3) 'a copy made with create_playlist_ex holds the 3 entries'
    Assert-Rig ($null -ne $copy -and $copy.Properties[$propertyA] -eq 'aabbcc') "$($rig.Name): a copy made from the side info carries the property ($($made[0] -replace "`t", ' '))"

    [void](Invoke-Driver $rig 'remove' @("$($copy.Index)"))
    $recycler = Invoke-Driver $rig 'recycler'
    Assert-Rig ($recycler.Count -ge 1 -and ($recycler[0] -split "`t")[2] -eq '3' -and ($recycler[0] -split "`t")[3] -eq 'prop-copy') "$($rig.Name): a removed playlist goes to foobar2000's recycler with its 3 entries ($($recycler -join '; ' -replace "`t", ' '))"
    if ($recycler.Count -gt 0) { [void](Invoke-Driver $rig 'restore' @('0')) }
    $restored = Find-Playlist $rig 'prop-copy' @($propertyA)
    Assert-Rig ($null -ne $restored -and $restored.Count -eq 3) "$($rig.Name): it comes back from the recycler with its 3 entries ($(if ($restored) { $restored.Count } else { 'not there' }))"
    Assert-Rig ($null -ne $restored -and $restored.Properties[$propertyA] -eq 'aabbcc') "$($rig.Name): and with its property"
}

function Test-SaveInModal($rig) {
    Write-Rig "  -- save from a timer, with and without a modal box ($($rig.Name))"
    $plain = Invoke-Driver $rig 'saveconfig'
    Assert-Rig ((Get-Field $plain 'returned') -eq '1') "$($rig.Name): main_saveconfig returns true from a timer handler ($($plain -join ' ' -replace "`t", ' '))"
    foreach ($mode in '', 'scoped') {
        $arguments = @('3000')
        if ($mode) { $arguments += $mode }
        [void](Invoke-Driver $rig 'modalbox' $arguments)
        Start-Sleep -Milliseconds 700
        $inside = Invoke-Driver $rig 'saveconfig'
        Assert-Rig ((Get-Field $inside 'returned') -eq '1' -and "$inside" -like "*modal_depth`t1*") "$($rig.Name): main_saveconfig returns true while a modal box is open ($(if ($mode) { 'with modal_dialog_scope' } else { 'plain MessageBox' }); $($inside -join ' ' -replace "`t", ' '))"
        Start-Sleep -Seconds 3
        $info = Invoke-Driver $rig 'info'
        Assert-Rig ((Get-Field $info 'modal_depth') -eq '0') 'the modal box closed'
    }
}

function Test-BigPlaylist($rig, $listFile) {
    Write-Rig "  -- a 4 MB playlist ($($rig.Name))"
    $index = (Invoke-Driver $rig 'create' @('big'))[0]
    $added = Invoke-Driver $rig 'additemsfile' @($index, 'end', $listFile) 60
    Note "$($rig.Name): 40,000 entries from paths: $($added -join ' ' -replace "`t", ' ')"
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $dump = Invoke-Driver $rig 'dump' @() 60
    Note "$($rig.Name): dump of every playlist with paths: $($dump.Count) lines, $([int]$watch.ElapsedMilliseconds) ms including the file round trip"
    $big = Find-Playlist $rig 'big' @()
    Assert-Rig ($null -ne $big -and $big.Count -eq 40000) 'the playlist holds 40,000 entries'
    $watch.Restart()
    [void](Invoke-Driver $rig 'removeitems' @($index, '10000', '20000') 60)
    $removeMs = [int]$watch.ElapsedMilliseconds
    $watch.Restart()
    [void](Invoke-Driver $rig 'reverse' @($index) 60)
    Note "$($rig.Name): removing 20,000 from the middle took $removeMs ms, reversing 20,000 took $([int]$watch.ElapsedMilliseconds) ms (each including about 100 ms of command polling)"
    [void](Invoke-Driver $rig 'remove' @($index))
}

function Test-LoadInfo($rig, $mode, $musicList, $expectedReal, $mustBeQuiet) {
    Write-Rig "  -- reading tags of entries added by path, mode $mode ($($rig.Name))"
    $index = (Invoke-Driver $rig 'create' @("tags $mode"))[0]
    [void](Invoke-Driver $rig 'additemsfile' @($index, 'end', $musicList) 60)
    $before = Get-RigDialogTitles $rig
    [void](Invoke-Driver $rig 'loadinfo' @('start', $index, $mode))
    $seen = @{}
    $watch = [Diagnostics.Stopwatch]::StartNew()
    do {
        Start-Sleep -Milliseconds 150
        foreach ($title in (Get-RigDialogTitles $rig)) { if ($before -notcontains $title) { $seen[$title] = $true } }
        $status = Invoke-Driver $rig 'loadinfo' @('status')
    } while ((Get-Field $status 'state') -eq 'running' -and $watch.Elapsed.TotalSeconds -lt 120)
    Assert-Rig ((Get-Field $status 'state') -eq 'done') "mode ${mode}: loading completed"
    Assert-Rig ([int](Get-Field $status 'loaded') -eq $expectedReal) "mode ${mode}: tags were read for the $expectedReal files that exist ($(Get-Field $status 'loaded'))"
    if ($mustBeQuiet) { Assert-Rig ($seen.Count -eq 0) "mode ${mode}: no window appeared while tags were read ($($seen.Keys -join ', '))" }
    Note "$($rig.Name): tag loading, mode ${mode}: windows seen: [$($seen.Keys -join ', ')]; $($status -join ', ' -replace "`t", '=')"
    [void](Invoke-Driver $rig 'remove' @($index))
}

try {
    $utf8 = New-Object Text.UTF8Encoding $false

    $listFile = Join-Path $Out 'paths-40000.txt'
    $paths = New-Object System.Collections.Generic.List[string]
    for ($i = 0; $i -lt 40000; $i++) {
        $paths.Add(('file://D:\Music\Artist Name {0:D3}\Album Title Number {1:D2} (Disc 1)\{2:D2} - A Track With A Reasonably Long Title {3:D5}.flac' -f ($i % 400), ($i % 37), ($i % 20 + 1), $i))
    }
    [IO.File]::WriteAllLines($listFile, $paths, $utf8)
    Note "path list: 40,000 lines, $((Get-Item $listFile).Length) bytes"

    $musicLists = @{}
    foreach ($mode in 'default', 'silent', 'spawn') {
        $music = Join-Path $rigFolder "music-$mode"
        New-Item -ItemType Directory -Force $music | Out-Null
        $musicPaths = New-Object System.Collections.Generic.List[string]
        for ($i = 0; $i -lt 6000; $i++) {
            $file = Join-Path $music ('track {0:D4}.wav' -f $i)
            if (-not (Test-Path $file)) { New-Wav $file 0.1 }
            $musicPaths.Add("file://$file")
        }
        for ($i = 0; $i -lt 500; $i++) { $musicPaths.Add(('file://{0}\missing {1:D4}.wav' -f $music, $i)) }
        $musicLists[$mode] = Join-Path $Out "music-$mode.txt"
        [IO.File]::WriteAllLines($musicLists[$mode], $musicPaths, $utf8)
    }
    Note 'music: 3 sets of 6,000 small WAV files and 500 missing paths'

    $running = @()
    foreach ($build in $builds.Keys) {
        Write-Rig "---- checks-$build"
        $v2 = -not $builds[$build].Old
        $rig = New-Instance "checks-$build" $build -Plain
        try {
            Test-Properties $rig $v2
            Test-Duplicate $rig
            Test-SaveInModal $rig
            Test-BigPlaylist $rig $listFile
            Test-LoadInfo $rig 'default' $musicLists['default'] 6000 $false
            if ($v2) { Test-LoadInfo $rig 'silent' $musicLists['silent'] 6000 $true }
            Test-LoadInfo $rig 'spawn' $musicLists['spawn'] 6000 $true
        } catch {
            Assert-Rig $false "$($rig.Name) stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
            Save-RigScreenshot (Join-Path $Out "$($rig.Name)-stopped.png")
            Write-RigWindows $rig 'stopped'
        }
        $running += $rig
    }

    Close-Rigs $running
} catch {
    Assert-Rig $false "scenario stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
} finally {
    Complete-RigRun $Out
}

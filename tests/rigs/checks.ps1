#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$propertyA = '7BE79936-C23C-436A-A0AC-4A34D72588D3'
$propertyB = '067D54F6-5A30-4E38-BF64-FEEBCB0EBE29'

function Note($text) { Write-Rig "note: $text" }

function Get-Value($lines, $key) {
    foreach ($line in $lines) {
        $parts = $line -split "`t"
        if ($parts[0] -eq $key) { return $parts[1] }
    }
    return $null
}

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

function Wait-Probe($rig, $verb, $seconds) {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    do {
        Start-Sleep -Milliseconds 100
        $status = Invoke-Driver $rig $verb @('status')
    } while ((Get-Value $status 'state') -eq 'running' -and $watch.Elapsed.TotalSeconds -lt $seconds)
    return $status
}

function Restart-AfterKill($rig) {
    Stop-RigHard $rig
    Start-Sleep -Milliseconds 500
    return (Start-Rig $rig)
}

function Test-Properties($rig, $isV2) {
    Write-Rig "  -- properties, save and kill ($($rig.Name))"
    $index = (Invoke-Driver $rig 'create' @('prop-test'))[0]
    [void](Invoke-Driver $rig 'additems' @($index, 'end', "0`tfile://C:\no such folder\a.flac", "0`tfile://C:\no such folder\b.flac", "3`tfile://C:\no such folder\c.cue"))
    if ($isV2) { Start-Sleep -Seconds 3 } else { [void](Invoke-Driver $rig 'saveconfig') }

    [void](Invoke-Driver $rig 'events' @('on'))
    [void](Invoke-Driver $rig 'setprop' @($index, $propertyA, 'aabbcc'))
    $events = Invoke-Driver $rig 'events'
    Note "$($rig.Name): playlist callbacks seen for a property write: $($events.Count) ($($events -join '; '))"
    [void](Invoke-Driver $rig 'events' @('off'))

    if ($isV2) {
        Start-Sleep -Seconds 3
    } else {
        $saved = Invoke-Driver $rig 'saveconfig'
        Note "$($rig.Name): saveconfig after a property-only change: $($saved -join ' ')"
    }
    Assert-Rig ((Restart-AfterKill $rig) -ge 0) 'restarted after a kill'
    $after = Find-Playlist $rig 'prop-test' @($propertyA, $propertyB)
    Assert-Rig ($null -ne $after -and $after.Count -eq 3) 'the playlist and its 3 entries survived the kill'
    $kept = ($null -ne $after -and $after.Properties[$propertyA] -eq 'aabbcc')
    Note "$($rig.Name): a property written to an otherwise unchanged playlist survived the kill: $kept"

    if (-not $isV2 -and $null -ne $after) {
        [void](Invoke-Driver $rig 'setprop' @("$($after.Index)", $propertyB, 'ddeeff'))
        Assert-Rig ((Restart-AfterKill $rig) -ge 0) 'restarted after a second kill'
        $control = Find-Playlist $rig 'prop-test' @($propertyA, $propertyB)
        $lost = ($null -ne $control -and -not $control.Properties.ContainsKey($propertyB))
        Note "$($rig.Name): a property written with no save was lost by the kill: $lost"
    }
}

function Test-Duplicate($rig) {
    Write-Rig "  -- duplicate and recycler ($($rig.Name))"
    $source = Find-Playlist $rig 'prop-test' @($propertyA)
    if ($null -eq $source) { Assert-Rig $false 'prop-test is there for the duplicate check'; return }
    $made = Invoke-Driver $rig 'duplicate' @("$($source.Index)", 'prop-copy')
    $copy = Find-Playlist $rig 'prop-copy' @($propertyA)
    Assert-Rig ($null -ne $copy -and $copy.Count -eq 3) 'a copy made with create_playlist_ex holds the 3 entries'
    Note "$($rig.Name): copy made from the side info ($($made[0] -replace "`t", ' ')) carries the property: $($null -ne $copy -and $copy.Properties.ContainsKey($propertyA))"

    [void](Invoke-Driver $rig 'remove' @("$($copy.Index)"))
    $recycler = Invoke-Driver $rig 'recycler'
    Note "$($rig.Name): recycler after remove_playlist: $($recycler.Count) entries ($($recycler -join '; ' -replace "`t", ' '))"
    if ($recycler.Count -gt 0) {
        [void](Invoke-Driver $rig 'restore' @('0'))
        $restored = Find-Playlist $rig 'prop-copy' @($propertyA)
        Note "$($rig.Name): restored from the recycler: $($null -ne $restored), entries $(if ($restored) { $restored.Count }), property kept: $($null -ne $restored -and $restored.Properties.ContainsKey($propertyA))"
    }
}

function Test-SaveInModal($rig) {
    Write-Rig "  -- save from a timer, with and without a modal box ($($rig.Name))"
    $plain = Invoke-Driver $rig 'saveconfig'
    Note "$($rig.Name): saveconfig from the timer handler: $($plain -join ' ' -replace "`t", ' ')"
    foreach ($mode in '', 'scoped') {
        $arguments = @('3000')
        if ($mode) { $arguments += $mode }
        [void](Invoke-Driver $rig 'modalbox' $arguments)
        Start-Sleep -Milliseconds 700
        $inside = Invoke-Driver $rig 'saveconfig'
        Note "$($rig.Name): saveconfig while a modal box is open ($(if ($mode) { 'with modal_dialog_scope' } else { 'plain MessageBox' })): $($inside -join ' ' -replace "`t", ' ')"
        Assert-Rig ((Get-Value $inside 'returned') -ne $null) 'saveconfig answered during the modal box'
        Start-Sleep -Seconds 3
        $info = Invoke-Driver $rig 'info'
        Assert-Rig ((Get-Value $info 'modal_depth') -eq '0') 'the modal box closed'
    }
}

function Test-Sockets($rig) {
    Write-Rig "  -- sockets on a message-only window ($($rig.Name))"
    $size = '4194304'
    [void](Invoke-Driver $rig 'sockprobe' @('start', $size))
    $status = Wait-Probe $rig 'sockprobe' 20
    Assert-Rig ((Get-Value $status 'state') -eq 'done' -and (Get-Value $status 'hash_match') -eq '1' -and (Get-Value $status 'received') -eq $size) '4 MB sent and received intact through WSAAsyncSelect sockets'
    Note "$($rig.Name): 4 MB loopback transfer: $($status -join ', ' -replace "`t", '=')"

    [void](Invoke-Driver $rig 'modalbox' @('4000'))
    Start-Sleep -Milliseconds 700
    [void](Invoke-Driver $rig 'sockprobe' @('start', $size))
    $status = Wait-Probe $rig 'sockprobe' 20
    Assert-Rig ((Get-Value $status 'state') -eq 'done' -and (Get-Value $status 'hash_match') -eq '1') 'the transfer completes while a modal box is open'
    Assert-Rig ((Get-Value $status 'modal_depth') -eq '1' -and (Get-Value $status 'messages_in_modal') -eq (Get-Value $status 'messages')) 'it ran inside the modal loop'
    Note "$($rig.Name): 4 MB transfer under a modal box: $($status -join ', ' -replace "`t", '=')"
    Start-Sleep -Seconds 4

    $id = [uint32]$rig.Process.Id
    $posted = [RigWindows]::Post($id, 'foobar2000 v', 0x0112, 0xF100, 0x66)
    Start-Sleep -Milliseconds 800
    $menus = [RigWindows]::CountClass($id, '#32768')
    Assert-Rig ($posted -and $menus -gt 0) "a menu is open ($menus)"
    Save-RigScreenshot (Join-Path $Out "$($rig.Name)-menu-open.png")
    [void](Invoke-Driver $rig 'sockprobe' @('start', $size))
    $status = Wait-Probe $rig 'sockprobe' 20
    $stillOpen = [RigWindows]::CountClass($id, '#32768')
    Assert-Rig ((Get-Value $status 'state') -eq 'done' -and (Get-Value $status 'hash_match') -eq '1' -and $stillOpen -gt 0) 'the transfer completes while a menu is open'
    Note "$($rig.Name): 4 MB transfer under an open menu: $($status -join ', ' -replace "`t", '=')"
    foreach ($press in 1, 2) {
        [void][RigWindows]::Post($id, 'foobar2000 v', 0x0100, 0x1B, 0)
        [void][RigWindows]::Post($id, 'foobar2000 v', 0x0101, 0x1B, 0)
        Start-Sleep -Milliseconds 300
    }
    Assert-Rig ([RigWindows]::CountClass($id, '#32768') -eq 0) 'the menu closed'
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
    } while ((Get-Value $status 'state') -eq 'running' -and $watch.Elapsed.TotalSeconds -lt 120)
    Assert-Rig ((Get-Value $status 'state') -eq 'done') "mode ${mode}: loading completed"
    Assert-Rig ([int](Get-Value $status 'loaded') -eq $expectedReal) "mode ${mode}: tags were read for the $expectedReal files that exist ($(Get-Value $status 'loaded'))"
    if ($mustBeQuiet) { Assert-Rig ($seen.Count -eq 0) "mode ${mode}: no window appeared while tags were read ($($seen.Keys -join ', '))" }
    Note "$($rig.Name): tag loading, mode ${mode}: windows seen: [$($seen.Keys -join ', ')]; $($status -join ', ' -replace "`t", '=')"
    [void](Invoke-Driver $rig 'remove' @($index))
}

function New-Wav($path) {
    $rate = 8000
    $samples = 800
    $stream = New-Object System.IO.MemoryStream
    $writer = New-Object System.IO.BinaryWriter $stream
    $writer.Write([Text.Encoding]::ASCII.GetBytes('RIFF'))
    $writer.Write([int](36 + $samples))
    $writer.Write([Text.Encoding]::ASCII.GetBytes('WAVEfmt '))
    $writer.Write([int]16)
    $writer.Write([int16]1)
    $writer.Write([int16]1)
    $writer.Write([int]$rate)
    $writer.Write([int]$rate)
    $writer.Write([int16]1)
    $writer.Write([int16]8)
    $writer.Write([Text.Encoding]::ASCII.GetBytes('data'))
    $writer.Write([int]$samples)
    $data = New-Object byte[] $samples
    for ($i = 0; $i -lt $samples; $i++) { $data[$i] = 128 }
    $writer.Write($data)
    $writer.Flush()
    [IO.File]::WriteAllBytes($path, $stream.ToArray())
}

try {
    $cache = Join-Path $root 'cache'
    $rigRoot = Join-Path $root 'rigs'
    $bin = Join-Path $root 'build\bin'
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
        $music = Join-Path $rigRoot "music-$mode"
        New-Item -ItemType Directory -Force $music | Out-Null
        $musicPaths = New-Object System.Collections.Generic.List[string]
        for ($i = 0; $i -lt 6000; $i++) {
            $file = Join-Path $music ('track {0:D4}.wav' -f $i)
            if (-not (Test-Path $file)) { New-Wav $file }
            $musicPaths.Add("file://$file")
        }
        for ($i = 0; $i -lt 500; $i++) { $musicPaths.Add(('file://{0}\missing {1:D4}.wav' -f $music, $i)) }
        $musicLists[$mode] = Join-Path $Out "music-$mode.txt"
        [IO.File]::WriteAllLines($musicLists[$mode], $musicPaths, $utf8)
    }
    Note 'music: 3 sets of 6,000 small WAV files and 500 missing paths'

    $definitions = @(
        @{ name = 'checks-1.6.20-x86'; installer = 'foobar2000_v1.6.20.exe'; platform = 'Win32'; v2 = $false },
        @{ name = 'checks-2.26.3-x86'; installer = 'foobar2000_v2.26.3.exe'; platform = 'Win32'; v2 = $true },
        @{ name = 'checks-2.26.3-x64'; installer = 'foobar2000-x64_v2.26.3.exe'; platform = 'x64'; v2 = $true }
    )
    $running = @()
    foreach ($definition in $definitions) {
        Write-Rig "---- $($definition.name)"
        $rig = New-Rig -Root $rigRoot -Name $definition.name -Installer (Join-Path $cache $definition.installer) -Platform $definition.platform
        Add-RigComponent $rig (Join-Path $bin "$($definition.platform)\foo_unison_testdriver.dll")
        Assert-Rig ((Start-Rig $rig) -ge 0) 'started'
        Assert-Rig (Close-RigFirstRunDialog $rig) 'closed the first-run appearance dialog'
        try {
            Test-Properties $rig $definition.v2
            Test-Duplicate $rig
            Test-SaveInModal $rig
            Test-Sockets $rig
            Test-BigPlaylist $rig $listFile
            Test-LoadInfo $rig 'default' $musicLists['default'] 6000 $false
            if ($definition.v2) { Test-LoadInfo $rig 'silent' $musicLists['silent'] 6000 $true }
            Test-LoadInfo $rig 'spawn' $musicLists['spawn'] 6000 $true
        } catch {
            Assert-Rig $false "$($definition.name) stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
            Save-RigScreenshot (Join-Path $Out "$($definition.name)-stopped.png")
            Write-RigWindows $rig 'stopped'
        }
        $running += $rig
    }

    Write-Rig '---- UDP between instances on one machine'
    $alive = @($running | Where-Object { $_.Process -and -not $_.Process.HasExited })
    if ($alive.Count -ge 2) {
        foreach ($rig in $alive) {
            $bound = $true
            try { [void](Invoke-Driver $rig 'udpprobe' @('listen', '47816')) } catch { $bound = $false; Write-Rig "    $($_.Exception.Message)" }
            Assert-Rig $bound "$($rig.Name) bound UDP 47816 with SO_REUSEADDR"
        }
        foreach ($target in '255.255.255.255', '192.168.1.255', '127.0.0.1', '192.168.1.93') {
            $sent = Invoke-Driver $alive[0] 'udpprobe' @('send', $target, '47816', "probe to $target")
            Start-Sleep -Milliseconds 400
            $receivers = @()
            foreach ($rig in $alive) {
                $got = Invoke-Driver $rig 'udpprobe' @('read')
                if ($got.Count -gt 0) { $receivers += "$($rig.Name) x$($got.Count)" }
            }
            Note "UDP to ${target}: $($sent -join ' ' -replace "`t", ' '); received by: $($receivers -join ', ')"
            if ($target -eq '255.255.255.255') { Assert-Rig ($receivers.Count -eq $alive.Count) 'a limited broadcast reaches every instance bound to the port' }
        }
        foreach ($rig in $alive) { [void](Invoke-Driver $rig 'udpprobe' @('stop')) }
    } else {
        Assert-Rig $false 'two instances are running for the UDP check'
    }

    foreach ($rig in $running) {
        $stopped = Stop-Rig $rig
        Assert-Rig $stopped.Clean "$($rig.Name) closed with exit code $($stopped.ExitCode)"
        $crashes = Get-RigCrashReports $rig
        Assert-Rig ($crashes.Count -eq 0) "$($rig.Name): no crash report ($($crashes.Count))"
        foreach ($crash in $crashes) { Copy-Item $crash.FullName (Join-Path $Out "$($rig.Name)-$($crash.Name)") }
    }
} catch {
    Assert-Rig $false "scenario stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
} finally {
    Complete-RigRun $Out
}

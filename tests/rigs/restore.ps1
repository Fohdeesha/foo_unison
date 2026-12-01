#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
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
$loadPlaylist = 'D94393D4-9DBB-4E5C-BE8C-BE9CA80E214D'
$cache = Join-Path $root 'cache'
$bin = Join-Path $root 'build\bin'
$port = 48081
$stampPattern = '^\d{4}-\d{2}-\d{2} \d{2}-\d{2}-\d{2} '
$u = [char]0x00DC
$o = [char]0x00F6
$a = [char]0x00C4
$note = [char]0x266B
$longFolder = "restore $($u)nic$($o)de f$($o)lder with spaces and a name long enough to take a backup path past the old limit"
$longName = "$($a)rger $note " + ('x' * 100)

function Note($text) { Write-Rig "note: $text" }

function Wait-Until {
    param([scriptblock]$Condition, [double]$TimeoutSeconds = 15)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while ($watch.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        if (& $Condition) { return $true }
        Start-Sleep -Milliseconds 200
    }
    return $false
}

function New-Instance([string]$name, [string]$installer, [string]$platform) {
    $rig = New-Rig -Root (Join-Path $root 'rigs') -Name $name -Installer (Join-Path $cache $installer) -Platform $platform
    Add-RigComponent $rig (Join-Path $bin "$platform\foo_unison_testdriver.dll")
    Add-RigComponent $rig (Join-Path $bin "$platform\foo_unison.dll")
    Assert-Rig ((Start-Rig $rig) -ge 0) "$name started"
    Assert-Rig (Close-RigFirstRunDialog $rig) "${name}: closed the first-run appearance dialog"
    return $rig
}

function Add-Playlist($rig, [string]$name, [string[]]$paths) {
    $index = (Invoke-Driver $rig 'create' @($name))[0]
    if ($paths.Count -gt 0) { [void](Invoke-Driver $rig 'additems' (@($index, 'end') + ($paths | ForEach-Object { "0`t$_" }))) }
    return $index
}

function Remove-Playlist($rig, [string]$name) {
    $lines = Invoke-Driver $rig 'list'
    foreach ($line in $lines) {
        $parts = $line -split "`t"
        if ($parts[0] -eq 'P' -and $parts[2] -ceq $name) {
            [void](Invoke-Driver $rig 'remove' @($parts[1]))
            return $true
        }
    }
    return $false
}

function Tracks([string]$folder, [int]$count) {
    return @(1..$count | ForEach-Object { "file://D:\Music\$folder\{0:D2}.flac" -f $_ })
}

function Get-Snapshot($rig) {
    $lists = New-Object System.Collections.Generic.List[object]
    $current = $null
    $lines = Invoke-Driver $rig 'dump' @($mirrorProperty) 60
    foreach ($line in $lines) {
        if ($line.StartsWith("P`t")) {
            $parts = $line -split "`t"
            $current = [pscustomobject]@{ Name = $parts[2]; Mirror = $false; Entries = New-Object System.Collections.Generic.List[string] }
            $lists.Add($current)
        } elseif ($line.StartsWith("X`t") -and $current) {
            $current.Mirror = $true
        } elseif ($line.StartsWith("E`t") -and $current) {
            $current.Entries.Add($line)
        }
    }
    return ,$lists.ToArray()
}

function Get-Backups($rig) {
    $folders = New-Object System.Collections.Generic.List[object]
    $state = 'folder'
    $current = $null
    $file = $null
    $lines = Invoke-Driver $rig 'backups' @() 120
    foreach ($line in $lines) {
        $parts = $line -split "`t"
        switch -CaseSensitive ($parts[0]) {
            'R' { $state = $parts[1] }
            'B' {
                $current = [pscustomobject]@{ Name = $parts[1]; Files = New-Object System.Collections.Generic.List[object] }
                $folders.Add($current)
                $file = $null
            }
            'F' {
                $file = [pscustomobject]@{ Name = $parts[1]; Count = [int]$parts[2]; Problem = $parts[3]; Entries = New-Object System.Collections.Generic.List[string] }
                $current.Files.Add($file)
            }
            'E' { if ($file) { $file.Entries.Add($line) } }
        }
    }
    return [pscustomobject]@{ State = $state; Folders = $folders.ToArray() }
}

function Find-Backups($rig, [string]$reason) {
    $pattern = '^\d{4}-\d{2}-\d{2} \d{2}-\d{2}-\d{2} ' + [regex]::Escape($reason) + '( \(\d+\))?$'
    return ,@((Get-Backups $rig).Folders | Where-Object { $_.Name -match $pattern })
}

function Get-Status($rig) {
    return (Get-PageText $rig $idStatus)
}

function Send-DriverCommand($rig, [string]$verb, [string[]]$arguments) {
    $rig.Counter++
    $name = '{0:D6}' -f $rig.Counter
    $partial = Join-Path $rig.Driver "$name.new"
    $command = Join-Path $rig.Driver "$name.cmd"
    [IO.File]::WriteAllText($partial, ((@($verb) + $arguments) -join "`n"), (New-Object Text.UTF8Encoding $false))
    [IO.File]::Move($partial, $command)
    return (Join-Path $rig.Driver "$name.out")
}

function Get-NewLists($rig, $before) {
    $after = Get-Snapshot $rig
    return ,@($after | Where-Object {
        $item = $_
        @($before | Where-Object { $_.Name -ceq $item.Name -and (($_.Entries -join "`n") -ceq ($item.Entries -join "`n")) }).Count -eq 0
    })
}

function Restore-ThroughMenu($rig, [string]$file, [string]$what) {
    $before = Get-Snapshot $rig
    $id = [uint32]$rig.Process.Id
    [void][RigWindows]::Activate($id, 'foobar2000')
    Start-Sleep -Milliseconds 500
    $reply = Send-DriverCommand $rig 'mainmenu' @($loadPlaylist)
    $dialog = Wait-Until { [RigWindows]::FindAnyWindow('Load Playlist') -ne [IntPtr]::Zero } 30
    Assert-Rig $dialog "${what}: File > Load playlist opened its file dialog"
    if (-not $dialog) {
        Write-RigWindows $rig 'no Load playlist dialog'
        if (Test-Path $reply) { Note "the menu command answered: $((Get-Content -LiteralPath $reply) -join ' ')" }
        Save-RigScreenshot (Join-Path $Out "$($rig.Name.Substring($rig.Name.Length - 6))-no-dialog.png")
        return $null
    }
    $owner = [RigWindows]::WindowProcess([RigWindows]::FindAnyWindow('Load Playlist'))
    $owning = Get-Process -Id $owner -ErrorAction SilentlyContinue
    Note "${what}: the dialog belongs to process $owner ($(if ($owning) { "$($owning.Name), $($owning.Path)" } else { 'gone' }); this foobar2000 is $id)"
    Start-Sleep -Milliseconds 500
    Save-RigScreenshot (Join-Path $Out "$($rig.Name.Substring($rig.Name.Length - 6))-load-dialog.png")
    Assert-Rig ([RigWindows]::SetAnyFileName('Load Playlist', $file) -ge 1) "${what}: the file name typed into the dialog"
    Start-Sleep -Milliseconds 300
    Assert-Rig ([RigWindows]::ClickAnyControl('Load Playlist', 1)) "${what}: Open pressed"
    $closed = Wait-Until { [RigWindows]::FindAnyWindow('Load Playlist') -eq [IntPtr]::Zero } 20
    Assert-Rig $closed "${what}: the dialog closed"
    $arrived = Wait-Until { (Get-NewLists $rig $before).Count -gt 0 } 20
    Assert-Rig $arrived "${what}: a new playlist appeared after Open"
    if (-not $arrived) { Write-RigWindows $rig 'after Open' }
    $answered = Wait-Until { Test-Path $reply } 20
    Assert-Rig $answered "${what}: the menu command finished"
    if ($answered) { Remove-Item $reply -Force -ErrorAction SilentlyContinue }
    return (Get-NewLists $rig $before)
}

$all = @()
try {
    $leader = New-Instance 'restore-leader-2.26.3-x64' 'foobar2000-x64_v2.26.3.exe' 'x64'
    $one = New-Instance "$longFolder 1.6.20" 'foobar2000_v1.6.20.exe' 'Win32'
    $two = New-Instance "$longFolder 2.26.3" 'foobar2000_v2.26.3.exe' 'Win32'
    $all = @($leader, $one, $two)
    Note "profile folders: $($one.Profile) ($($one.Profile.Length) characters), $($two.Profile)"

    [void](Add-Playlist $leader 'AC/DC: Live?' (Tracks 'ACDC' 2))
    [void](Add-Playlist $leader 'Rock' (Tracks 'Rock' 3))
    [void](Add-Playlist $leader 'Gone soon' (Tracks 'Gone soon' 2))
    foreach ($i in 1..4) { [void](Add-Playlist $leader "Keep $i" (Tracks "Keep $i" 2)) }
    foreach ($follower in $one, $two) {
        [void](Add-Playlist $follower 'AC/DC: Live?' (Tracks 'ACDC' 2))
        [void](Add-Playlist $follower 'CON' (Tracks 'Device' 1))
        [void](Add-Playlist $follower 'Rock' (Tracks 'Rock' 3))
        [void](Add-Playlist $follower 'rock' (Tracks 'small rock' 2))
        [void](Add-Playlist $follower $longName (Tracks 'Long' 2))
    }

    Write-Rig '---- the leader, then two followers in long folders with odd playlist names'
    Assert-Rig (Open-UnisonPage $leader) 'leader: the page opens'
    Assert-Rig ((Set-PageChoice $leader $idRole 1) -and (Set-PageText $leader $idPort "$port") -and (Push-RigApply $leader)) 'leader: Leader applied'
    Assert-Rig (Wait-Until { (Get-Status $leader) -like "Listening on port $port.*" } 20) "leader listens: '$(Get-Status $leader)'"
    Assert-Rig (Close-UnisonPage $leader) "$($leader.Name): the page closes"

    foreach ($follower in $one, $two) {
        $before = Get-Snapshot $follower
        Assert-Rig (Open-UnisonPage $follower) "$($follower.Name): the page opens"
        $done = Set-PageChoice $follower $idRole 2
        Start-Sleep -Seconds 3
        $done = (Set-PageChoice $follower $idMain 0) -and (Set-PageText $follower $idAddress "127.0.0.1:$port") -and $done
        Assert-Rig ($done -and (Push-RigApply $follower)) "$($follower.Name): Follower applied"
        Assert-Rig (Wait-Until { (Get-Status $follower) -like 'Connected to *' } 30) "$($follower.Name) follows: '$(Get-Status $follower)'"
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
        Start-Sleep -Seconds 3
        $first = Find-Backups $follower 'before following'
        Assert-Rig ($first.Count -eq 1) "$($follower.Name): one backup of everything ($($first.Count))"
        if ($first.Count -lt 1) { continue }
        $folder = $first[0]
        Note "$($follower.Name) saved: $(@($folder.Files | ForEach-Object { "$($_.Name):$($_.Count)" }) -join ' | ')"
        Assert-Rig ($folder.Files.Count -eq $before.Count) "$($follower.Name): one file for each of its $($before.Count) playlists ($($folder.Files.Count))"
        foreach ($expected in 'AC_DC_ Live_', '_CON', 'Rock', 'rock (2)') {
            Assert-Rig (@($folder.Files | Where-Object { $_.Name -ceq $expected }).Count -eq 1) "$($follower.Name): a file named '$expected.fpl'"
        }
        foreach ($list in $before) {
            $same = @($folder.Files | Where-Object { $_.Problem -eq '-' -and (($_.Entries -join "`n") -ceq ($list.Entries -join "`n")) })
            Assert-Rig ($same.Count -ge 1) "$($follower.Name): '$($list.Name.Substring(0, [Math]::Min(30, $list.Name.Length)))' is in the backup with its $($list.Entries.Count) tracks"
        }
        $long = @($folder.Files | Where-Object { $_.Name.StartsWith("$($a)rger $note") })
        Assert-Rig ($long.Count -eq 1) "$($follower.Name): the long name has one file"
        if ($long.Count -eq 1) {
            $bytes = [Text.Encoding]::UTF8.GetByteCount($long[0].Name)
            $path = Join-Path (Join-Path (Join-Path $follower.Profile 'unison-backups') $folder.Name) "$($long[0].Name).fpl"
            Assert-Rig ($bytes -le 80) "$($follower.Name): the long name was cut to $bytes bytes"
            Assert-Rig ($path.Length -gt 260) "$($follower.Name): that file's path is $($path.Length) characters long, past the old 260"
            Assert-Rig ($long[0].Count -eq 2 -and $long[0].Problem -eq '-') "$($follower.Name): and it reads back with its 2 tracks"
        }
        $taken = Find-Backups $follower 'before taking over playlists'
        Assert-Rig ($taken.Count -eq 1) "$($follower.Name): one backup before taking over ($($taken.Count))"
        $now = Get-Snapshot $follower
        Assert-Rig (@($now | Where-Object { $_.Name -ceq 'rock' -and -not $_.Mirror -and $_.Entries.Count -eq 2 }).Count -eq 1) "$($follower.Name): its own 'rock' is still its own"
        Assert-Rig (@($now | Where-Object { $_.Name -ceq 'CON' -and $_.Entries.Count -eq 1 }).Count -eq 1) "$($follower.Name): its 'CON' is still there"
        Assert-Rig (@($now | Where-Object { $_.Name -ceq 'Gone soon' -and $_.Mirror }).Count -eq 1) "$($follower.Name): the leader's 'Gone soon' arrived"
    }

    Write-Rig '---- the leader deletes one playlist; the followers save it, delete it, and it is loaded back through File > Load playlist'
    $original = @((Get-Snapshot $one) | Where-Object { $_.Name -ceq 'Gone soon' })
    Assert-Rig (Remove-Playlist $leader 'Gone soon') 'leader: Gone soon removed'
    foreach ($follower in $one, $two) {
        Assert-Rig (Wait-Until { @((Get-Snapshot $follower) | Where-Object { $_.Name -ceq 'Gone soon' }).Count -eq 0 } 20) "$($follower.Name): its mirror of Gone soon was deleted"
        $saved = Find-Backups $follower 'before deleting mirrors'
        Assert-Rig ($saved.Count -eq 1) "$($follower.Name): one backup before deleting ($($saved.Count))"
        if ($saved.Count -lt 1) { continue }
        $file = Join-Path (Join-Path (Join-Path $follower.Profile 'unison-backups') $saved[0].Name) 'Gone soon.fpl'
        Assert-Rig (Test-Path -LiteralPath $file) "$($follower.Name): the file is $file"
        $loaded = Restore-ThroughMenu $follower $file $follower.Name
        if ($null -eq $loaded) { continue }
        $match = @($loaded | Where-Object { $original.Count -eq 1 -and (($_.Entries -join "`n") -ceq ($original[0].Entries -join "`n")) })
        Assert-Rig ($match.Count -ge 1) "$($follower.Name): the playlist came back through File > Load playlist with its $($original[0].Entries.Count) tracks (as '$(@($loaded | ForEach-Object { $_.Name }) -join "', '")')"
    }

    foreach ($rig in $all) {
        $stopped = Stop-Rig $rig
        Assert-Rig $stopped.Clean "$($rig.Name) closes cleanly ($($stopped.Milliseconds) ms, exit code $($stopped.ExitCode))"
        Assert-Rig ((Get-RigCrashReports $rig).Count -eq 0) "$($rig.Name): no crash report"
    }
} catch {
    Assert-Rig $false "restore stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'restore-stopped.png')
} finally {
    [void][RigWindows]::CloseAnyWindow('Load Playlist')
    foreach ($rig in $all) { Stop-RigHard $rig }
    Complete-RigRun $Out
}

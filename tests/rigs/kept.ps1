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
$idOrder = 1301
$idResult = 1306
$options = 'Unison: mirror options'
$mirrorProperty = '9B526E5C-C5B7-4FE6-B2E7-C4DDFC882998'
$cache = Join-Path $root 'cache'
$bin = Join-Path $root 'build\bin'
$port = 48091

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

function Tracks([string]$folder, [int[]]$numbers) {
    return @($numbers | ForEach-Object { "file://D:\Music\$folder\{0:D2}.flac" -f $_ })
}

function Add-Playlist($rig, [string]$name, [string[]]$paths) {
    $index = (Invoke-Driver $rig 'create' @($name))[0]
    if ($paths.Count -gt 0) { [void](Invoke-Driver $rig 'additems' (@($index, 'end') + ($paths | ForEach-Object { "0`t$_" }))) }
    return $index
}

function Get-Snapshot($rig) {
    $lists = New-Object System.Collections.Generic.List[object]
    $current = $null
    $lines = Invoke-Driver $rig 'dump' @($mirrorProperty) 60
    foreach ($line in $lines) {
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
    return (@($paths | ForEach-Object { ($_ -split '\\')[-2] + ' ' + [IO.Path]::GetFileNameWithoutExtension($_) }) -join ', ')
}

function Assert-List($rig, [string]$name, [string[]]$expected, [string]$what, [double]$timeout = 20) {
    $same = Wait-Until { $list = Get-List $rig $name; $list -and $list.Mirror -and (($list.Paths -join '|') -ceq ($expected -join '|')) } $timeout
    $list = Get-List $rig $name
    $seen = if ($list) { "$(Short $list.Paths)$(if (-not $list.Mirror) { ' (not a mirror)' })" } else { 'missing' }
    Assert-Rig $same "$($rig.Name): $what ($seen)"
}

function Get-OwnDifference($rig) {
    $lists = Get-Snapshot $rig
    $mirrorNames = [string[]]@($lists | Where-Object { $_.Mirror } | ForEach-Object { $_.Name })
    return (Compare-RigLists $rig.Own @($lists | Where-Object { -not $_.Mirror }) -MayBeGone $mirrorNames)
}

function Show-Difference([string]$difference) {
    if ($difference) { return " - $difference" }
    return ''
}

function Get-BackupFolders($rig) {
    $folders = New-Object System.Collections.Generic.List[object]
    $current = $null
    $file = $null
    $lines = Invoke-Driver $rig 'backups' @() 120
    foreach ($line in $lines) {
        $parts = $line -split "`t"
        if ($parts[0] -eq 'B') {
            $current = [pscustomobject]@{ Name = $parts[1]; Files = New-Object System.Collections.Generic.List[object] }
            $folders.Add($current)
            $file = $null
        } elseif ($parts[0] -eq 'F' -and $current) {
            $file = [pscustomobject]@{ Name = $parts[1]; Problem = $parts[3]; Paths = New-Object System.Collections.Generic.List[string] }
            $current.Files.Add($file)
        } elseif ($parts[0] -eq 'E' -and $file) {
            $file.Paths.Add((($line -split "`t", 3)[2] -replace '\\\\', '\'))
        }
    }
    return ,$folders.ToArray()
}

function Get-Status($rig) {
    return (Get-PageText $rig $idStatus)
}

function Find-Index($rig, [string]$name) {
    $list = Get-List $rig $name
    if (-not $list) { throw "no playlist $name on $($rig.Name)" }
    return $list.Index
}

function Open-Options($rig) {
    Assert-Rig (Open-UnisonPage $rig) "$($rig.Name): the page opens"
    $id = [uint32]$rig.Process.Id
    Assert-Rig ([RigWindows]::ClickButton($id, 'Preferences', 'Mirror options')) "$($rig.Name): Mirror options pressed"
    $open = Wait-Until { [RigWindows]::FindWindow($id, $options) -ne [IntPtr]::Zero } 10
    Assert-Rig $open "$($rig.Name): the mirror options window opened"
    return $open
}

function Close-Options($rig, [string]$button) {
    $id = [uint32]$rig.Process.Id
    Assert-Rig ([RigWindows]::ClickButton($id, $options, $button)) "$($rig.Name): $button pressed in the mirror options window"
    Assert-Rig (Wait-Until { [RigWindows]::FindWindow($id, $options) -eq [IntPtr]::Zero } 10) "$($rig.Name): the mirror options window closed"
}

$all = @()
try {
    $leader = New-Instance 'kept-leader-2.26.3-x64' 'foobar2000-x64_v2.26.3.exe' 'x64'
    $one = New-Instance 'kept-follower-1.6.20' 'foobar2000_v1.6.20.exe' 'Win32'
    $two = New-Instance 'kept-follower-2.26.3-x86' 'foobar2000_v2.26.3.exe' 'Win32'
    $all = @($leader, $one, $two)
    $followers = @($one, $two)

    [void](Add-Playlist $leader 'Rock' (Tracks 'Rock' (1..5)))
    [void](Add-Playlist $leader 'Jazz' (Tracks 'Jazz' (1..4)))
    [void](Add-Playlist $leader 'Pop' (Tracks 'Pop' (1..3)))
    [void](Add-Playlist $leader 'Folk' (Tracks 'Folk' (1..3)))

    Write-Rig '---- a leader and two followers with the mirror options as they come (all on)'
    Assert-Rig (Open-UnisonPage $leader) 'leader: the page opens'
    Assert-Rig ((Set-PageChoice $leader $idRole 1) -and (Set-PageText $leader $idPort "$port") -and (Push-RigApply $leader)) 'leader: Leader applied'
    Assert-Rig (Wait-Until { (Get-Status $leader) -like "Listening on port $port.*" } 20) "leader listens: '$(Get-Status $leader)'"
    Assert-Rig (Close-UnisonPage $leader) "$($leader.Name): the page closes"
    foreach ($follower in $followers) {
        $follower | Add-Member -NotePropertyName Own -NotePropertyValue (Get-Snapshot $follower) -Force
        Assert-Rig (Open-UnisonPage $follower) "$($follower.Name): the page opens"
        $done = Set-PageChoice $follower $idRole 2
        Start-Sleep -Seconds 3
        $done = (Set-PageChoice $follower $idMain 0) -and (Set-PageText $follower $idAddress "127.0.0.1:$port") -and $done
        Assert-Rig ($done -and (Push-RigApply $follower)) "$($follower.Name): Follower applied"
        Assert-Rig (Wait-Until { (Get-Status $follower) -like 'Connected to *' } 30) "$($follower.Name) follows: '$(Get-Status $follower)'"
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
        Assert-List $follower 'Rock' (Tracks 'Rock' (1..5)) 'Rock arrived'
        Assert-List $follower 'Pop' (Tracks 'Pop' (1..3)) 'Pop arrived'
    }

    Write-Rig '---- on each follower: a track moved in Rock, one removed from Jazz, one added to Pop'
    foreach ($follower in $followers) {
        [void](Invoke-Driver $follower 'moveitem' @("$(Find-Index $follower 'Rock')", '4', '0'))
        [void](Invoke-Driver $follower 'removeitems' @("$(Find-Index $follower 'Jazz')", '1', '1'))
        [void](Invoke-Driver $follower 'additems' @("$(Find-Index $follower 'Pop')", '1', "0`tfile://D:\Music\Mine\added here.flac"))
    }
    Start-Sleep -Seconds 4
    $mine = 'file://D:\Music\Mine\added here.flac'
    foreach ($follower in $followers) {
        $copies = Get-OwnDifference $follower
        Assert-Rig ($copies -eq '') "$($follower.Name): no local copy was made, and besides the mirrors there are only its own playlists$(Show-Difference $copies)"
        Assert-List $follower 'Rock' (Tracks 'Rock' 5, 1, 2, 3, 4) 'Rock keeps my order and stays a mirror'
        Assert-List $follower 'Jazz' (Tracks 'Jazz' 1, 3, 4) 'Jazz stays a mirror without the track I removed'
        Assert-List $follower 'Pop' (@((Tracks 'Pop' 1)) + @($mine) + @((Tracks 'Pop' 2, 3))) 'Pop stays a mirror with the track I added'
    }

    Write-Rig '---- the leader adds to Rock and Jazz and reverses Pop'
    [void](Invoke-Driver $leader 'additems' @("$(Find-Index $leader 'Rock')", 'end', "0`t$(@(Tracks 'Rock' 6)[0])"))
    [void](Invoke-Driver $leader 'additems' @("$(Find-Index $leader 'Jazz')", 'end', "0`t$(@(Tracks 'Jazz' 5)[0])"))
    [void](Invoke-Driver $leader 'reverse' @("$(Find-Index $leader 'Pop')"))
    foreach ($follower in $followers) {
        Assert-List $follower 'Rock' (Tracks 'Rock' 5, 6, 1, 2, 3, 4) 'the new Rock track sits after the track it follows on the leader, in my order'
        Assert-List $follower 'Jazz' (Tracks 'Jazz' 1, 3, 4, 5) 'the new Jazz track arrived and the removed one stayed out'
        Assert-List $follower 'Pop' (@((Tracks 'Pop' 3, 2, 1)) + @($mine)) 'Pop took the leader''s new order with my track after its neighbour'
        $copies = Get-OwnDifference $follower
        Assert-Rig ($copies -eq '') "$($follower.Name): still no local copy, and besides the mirrors only its own playlists$(Show-Difference $copies)"
    }

    Write-Rig '---- the 1.6.20 follower is closed and started again; its changes are still kept'
    $stopped = Stop-Rig $one
    Assert-Rig $stopped.Clean "$($one.Name) closes cleanly ($($stopped.Milliseconds) ms)"
    Assert-Rig ((Start-Rig $one) -ge 0) "$($one.Name) started again"
    Assert-Rig (Open-UnisonPage $one) "$($one.Name): the page opens"
    Assert-Rig (Wait-Until { (Get-Status $one) -like 'Connected to *' } 30) "$($one.Name) follows again: '$(Get-Status $one)'"
    Assert-Rig (Close-UnisonPage $one) "$($one.Name): the page closes"
    [void](Invoke-Driver $leader 'additems' @("$(Find-Index $leader 'Rock')", 'end', "0`t$(@(Tracks 'Rock' 7)[0])"))
    foreach ($follower in $followers) {
        Assert-List $follower 'Rock' (Tracks 'Rock' 5, 6, 7, 1, 2, 3, 4) 'after the restart my order holds and the leader''s next track arrives'
        Assert-List $follower 'Jazz' (Tracks 'Jazz' 1, 3, 4, 5) 'Jazz is as it was'
    }

    Write-Rig '---- Use the leader''s order, from the mirror options window'
    foreach ($follower in $followers) {
        if (Open-Options $follower) {
            Save-RigWindowShot $follower $options (Join-Path $Out "$($follower.Name)-options.png")
            Assert-Rig ([RigWindows]::ClickButton([uint32]$follower.Process.Id, $options, "Use the leader's order")) "$($follower.Name): Use the leader's order pressed"
            Assert-Rig (Wait-Until { (Get-WindowText $follower $options $idResult) -like '*back to the leader''s order*' } 10) "$($follower.Name): the window says '$(Get-WindowText $follower $options $idResult)'"
            Close-Options $follower 'OK'
        }
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
        Assert-List $follower 'Rock' (Tracks 'Rock' (1..7)) 'Rock is back in the leader''s order'
        Assert-List $follower 'Pop' (@((Tracks 'Pop' 3, 2, 1)) + @($mine)) 'Pop keeps the track I added'
        Assert-List $follower 'Jazz' (Tracks 'Jazz' 1, 3, 4, 5) 'Jazz keeps the track I removed out'
    }

    Write-Rig '---- Make exact copies again, after a backup'
    $leaderLists = Get-Snapshot $leader
    foreach ($follower in $followers) {
        $changed = @((Get-Snapshot $follower) | Where-Object { $_.Mirror } | Where-Object {
            $mirror = $_
            $source = @($leaderLists | Where-Object { $_.Name -ceq $mirror.Name })
            $source.Count -ne 1 -or (($source[0].Paths -join '|') -cne ($mirror.Paths -join '|'))
        })
        Note "$($follower.Name): mirrors that differ from the leader before Make exact copies again: $(@($changed | ForEach-Object { "$($_.Name) ($(Short $_.Paths))" }) -join '; ')"
        if (Open-Options $follower) {
            $id = [uint32]$follower.Process.Id
            Assert-Rig ([RigWindows]::ClickButton($id, $options, 'Make exact copies again')) "$($follower.Name): Make exact copies again pressed"
            $asked = Wait-Until { [RigWindows]::ClickButtonAnywhere($id, 'Yes') } 10
            Assert-Rig $asked "$($follower.Name): the question was answered Yes"
            Assert-Rig (Wait-Until { (Get-WindowText $follower $options $idResult) -like '*exact cop*' } 10) "$($follower.Name): the window says '$(Get-WindowText $follower $options $idResult)'"
            Close-Options $follower 'OK'
        }
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
        Assert-List $follower 'Jazz' (Tracks 'Jazz' (1..5)) 'Jazz is an exact copy again'
        Assert-List $follower 'Pop' (Tracks 'Pop' 3, 2, 1) 'Pop is an exact copy again'
        $saved = @((Get-BackupFolders $follower) | Where-Object { $_.Name -like '* before making exact copies' })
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
        if (Open-Options $follower) {
            Assert-Rig ([RigWindows]::SetChecked([uint32]$follower.Process.Id, $options, $idOrder, $false)) "$($follower.Name): moving tracks switched off"
            Close-Options $follower 'OK'
        }
        Assert-Rig (Push-RigApply $follower) "$($follower.Name): Apply"
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
        Assert-List $follower 'Folk' (Tracks 'Folk' (1..3)) 'Folk is in step before the move' 30
        [void](Invoke-Driver $follower 'moveitem' @("$(Find-Index $follower 'Folk')", '2', '0'))
        $split = Wait-Until { @((Get-Snapshot $follower) | Where-Object { $_.Name -ceq 'Folk (local)' -and -not $_.Mirror }).Count -eq 1 } 15
        $copy = @((Get-Snapshot $follower) | Where-Object { $_.Name -ceq 'Folk (local)' -and -not $_.Mirror })
        Assert-Rig ($split -and $copy.Count -eq 1 -and (($copy[0].Paths -join '|') -ceq ((Tracks 'Folk' 3, 1, 2) -join '|'))) "$($follower.Name): the moved Folk was kept as Folk (local) in my order ($(if ($copy.Count -eq 1) { Short $copy[0].Paths } else { "$($copy.Count) copies" }))"
        Assert-List $follower 'Folk' (Tracks 'Folk' (1..3)) 'and the mirror Folk is back in the leader''s order'
        $follower.Own = @(@($follower.Own) + $copy)
        $copies = Get-OwnDifference $follower
        Assert-Rig ($copies -eq '') "$($follower.Name): Folk (local) is the only playlist added beside the mirrors$(Show-Difference $copies)"
    }

    foreach ($rig in $all) {
        $stopped = Stop-Rig $rig
        Assert-Rig $stopped.Clean "$($rig.Name) closes cleanly ($($stopped.Milliseconds) ms, exit code $($stopped.ExitCode))"
        Assert-Rig ((Get-RigCrashReports $rig).Count -eq 0) "$($rig.Name): no crash report"
    }
} catch {
    Assert-Rig $false "kept stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'kept-stopped.png')
} finally {
    foreach ($rig in $all) { [void][RigWindows]::CloseWindow([uint32]$rig.Process.Id, $options) }
    foreach ($rig in $all) { Stop-RigHard $rig }
    Complete-RigRun $Out
}

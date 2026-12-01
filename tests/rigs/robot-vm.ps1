#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [Parameter(Mandatory = $true)][ValidateSet('leader', 'follower')][string]$Phase,
    [string]$RobotAddress = '192.168.1.90',
    [int]$Port = 47816,
    [string]$ClashFile = '',
    [int]$Seconds = 600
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
$bin = Join-Path $root 'build\bin'
$ignored = @('selection', 'library viewer selection')
$ClashName = if ($ClashFile) { ([IO.File]::ReadAllLines($ClashFile, [Text.Encoding]::UTF8))[0] } else { '' }

function Note($text) { Write-Rig "note: $text" }

function Wait-Until {
    param([scriptblock]$Condition, [double]$TimeoutSeconds = 15)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while ($watch.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        if (& $Condition) { return $true }
        Start-Sleep -Milliseconds 500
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

function Read-Lists([string[]]$lines) {
    $lists = New-Object System.Collections.Generic.List[object]
    $current = $null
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
    return , $lists.ToArray()
}

function Get-Signature($lists) {
    return (@($lists | Sort-Object Name | ForEach-Object { $_.Name + "`n" + ($_.Entries -join "`n") }) -join "`n--`n")
}

function Get-Truth {
    $file = Join-Path $Out 'truth.txt'
    $result = Invoke-Client @('fetch', $RobotAddress, "$Port", $file)
    if (@($result | Where-Object { $_ -like "result`tok*" }).Count -ne 1) { return $null }
    return , @((Read-Lists ([IO.File]::ReadAllLines($file))) | Where-Object { $ignored -notcontains $_.Name.ToLowerInvariant() })
}

function Get-Mirrors($rig) {
    $lines = Invoke-Driver $rig 'dump' @($mirrorProperty) 120
    return , @((Read-Lists $lines) | Where-Object { $_.Mirror })
}

function Get-Everything($rig) {
    $lines = Invoke-Driver $rig 'dump' @($mirrorProperty) 120
    return , (Read-Lists $lines)
}

$all = @()
try {
    if ($Phase -eq 'leader') {
        $followers = @(
            (New-Instance 'robot-follower-1.6.20' 'foobar2000_v1.6.20.exe' 'Win32'),
            (New-Instance 'robot-follower-2.26.3-x64' 'foobar2000-x64_v2.26.3.exe' 'x64'),
            (New-Instance 'robot-follower-2.26.3-x86' 'foobar2000_v2.26.3.exe' 'Win32')
        )
        $all = $followers
        $truth = $null
        Assert-Rig (Wait-Until { $script:truth = Get-Truth; $null -ne $script:truth } 300) "the leader on $RobotAddress answers a fetch of every playlist"
        $entries = 0
        foreach ($list in $truth) { $entries += $list.Entries.Count }
        Note "the leader shares $($truth.Count) playlists with $entries entries"
        $started = Get-Date
        foreach ($follower in $followers) {
            Assert-Rig (Open-UnisonPage $follower) "$($follower.Name): the page opens"
            $done = Set-PageChoice $follower $idRole 2
            $searched = Wait-Until { (Get-PageChoiceCount $follower $idMain) -ge 2 } 15
            Note "$($follower.Name): the search found the leader by itself: $searched ($(Get-PageText $follower $idStatus))"
            $done = (Set-PageChoice $follower $idMain 0) -and (Set-PageText $follower $idAddress "${RobotAddress}:$Port") -and $done
            Assert-Rig ($done -and (Push-RigApply $follower)) "$($follower.Name): Follower applied"
            Assert-Rig (Wait-Until { (Get-PageText $follower $idStatus) -like 'Connected to *' } 60) "$($follower.Name) follows: '$(Get-PageText $follower $idStatus)'"
            Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
        }
        $wanted = Get-Signature $truth
        foreach ($follower in $followers) {
            $same = Wait-Until { (Get-Signature (Get-Mirrors $follower)) -ceq $wanted } 300
            Note "$($follower.Name): first sync done $([int]((Get-Date) - $started).TotalSeconds) s after the first Apply"
            Assert-Rig $same "$($follower.Name): every playlist of the leader is mirrored exactly"
        }
        $events = @{}
        $deadline = (Get-Date).AddSeconds(240)
        while ((Get-Date) -lt $deadline) {
            foreach ($follower in $followers) {
                $test = @((Get-Mirrors $follower) | Where-Object { $_.Name -like 'Unison test*' })
                $state = if ($test.Count -eq 0) { 'none' } else { "$($test[0].Name) $($test[0].Entries.Count)" }
                $key = "$($follower.Name) $state"
                if (-not $events.ContainsKey($key)) {
                    $events[$key] = Get-Date
                    Note "$($follower.Name): Unison test is now '$state' at $(Get-Date -Format 'HH:mm:ss')"
                }
            }
            Start-Sleep -Seconds 1
        }
        foreach ($follower in $followers) {
            foreach ($state in @('Unison test 3', 'Unison test 4', 'Unison test renamed 4')) {
                Assert-Rig ($events.ContainsKey("$($follower.Name) $state")) "$($follower.Name): saw '$state'"
            }
            $all_lists = Get-Everything $follower
            Assert-Rig (@($all_lists | Where-Object { $_.Name -like 'Unison test*' }).Count -eq 0) "$($follower.Name): the deleted test playlist is gone"
            $beside = @($all_lists | Where-Object { -not $_.Mirror -and $ignored -notcontains $_.Name.ToLowerInvariant() -and $_.Name -cne 'Default' -and $_.Name -cne 'Default Playlist' })
            Assert-Rig ($beside.Count -eq 0) "$($follower.Name): no playlist beside the mirrors and the install's own default playlist ($(@($beside | ForEach-Object { "'$($_.Name)' $($_.Entries.Count) tracks" }) -join ', '))"
            Assert-Rig ((Get-Signature (Get-Mirrors $follower)) -ceq $wanted) "$($follower.Name): still exactly the leader's playlists"
        }
    } else {
        $leader = New-Instance 'robot-leader-1.6.20' 'foobar2000_v1.6.20.exe' 'Win32'
        $all = @($leader)
        $tracks = { param([string]$folder, [int]$count) 1..$count | ForEach-Object { "0`tfile://D:\Music\Unison $folder\{0:D2}.flac" -f $_ } }
        foreach ($set in @(@('Unison A', 'A', 10), @('Unison B', 'B', 5), @('Unison C', 'C', 3), @($ClashName, 'Clash', 2))) {
            $index = (Invoke-Driver $leader 'create' @($set[0]))[0]
            [void](Invoke-Driver $leader 'additems' (@("$index", 'end') + @(& $tracks $set[1] $set[2])))
        }
        Assert-Rig (Open-UnisonPage $leader) 'leader: the page opens'
        Assert-Rig ((Set-PageChoice $leader $idRole 1) -and (Set-PageText $leader $idPort "$Port") -and (Push-RigApply $leader)) 'leader: Leader applied'
        Assert-Rig (Wait-Until { (Get-PageText $leader $idStatus) -like "Listening on port $Port.*" } 20) "leader listens: '$(Get-PageText $leader $idStatus)'"
        Assert-Rig (Wait-Until { (Get-PageText $leader $idStatus) -like '*Followers connected: 1*' } 300) "robot-pc connected: '$(Get-PageText $leader $idStatus)'"
        Assert-Rig (Close-UnisonPage $leader) 'leader: the page closes'
        Start-Sleep -Seconds 60
        $lists = Invoke-Driver $leader 'list'
        $indexOf = @{}
        foreach ($line in $lists) { $parts = $line -split "`t"; if ($parts[0] -eq 'P') { $indexOf[$parts[2]] = $parts[1] } }
        [void](Invoke-Driver $leader 'additems' @($indexOf['Unison A'], 'end', "0`tfile://D:\Music\Unison A\11.flac"))
        Note 'appended track 11 to Unison A'
        Start-Sleep -Seconds 20
        [void](Invoke-Driver $leader 'remove' @($indexOf['Unison B']))
        Note 'deleted Unison B'
        $deadline = (Get-Date).AddSeconds($Seconds)
        Assert-Rig (Open-UnisonPage $leader) 'leader: the page opens again'
        $gone = $false
        $back = $false
        while ((Get-Date) -lt $deadline) {
            $status = Get-PageText $leader $idStatus
            if (-not $gone -and $status -like '*Followers connected: 0*') { $gone = $true; Note "robot-pc left at $(Get-Date -Format 'HH:mm:ss')" }
            if ($gone -and -not $back -and $status -like '*Followers connected: 1*') { $back = $true; Note "robot-pc came back at $(Get-Date -Format 'HH:mm:ss')" }
            if ($back -and $status -like '*Followers connected: 0*') { Note "robot-pc left again at $(Get-Date -Format 'HH:mm:ss')"; break }
            Start-Sleep -Seconds 2
        }
        Assert-Rig ($gone -and $back) 'robot-pc left for its restart and came back'
        Assert-Rig (Close-UnisonPage $leader) 'leader: the page closes'
    }
    foreach ($rig in $all) {
        $stopped = Stop-Rig $rig
        Assert-Rig $stopped.Clean "$($rig.Name) closes cleanly ($($stopped.Milliseconds) ms)"
        Assert-Rig ((Get-RigCrashReports $rig).Count -eq 0) "$($rig.Name): no crash report"
    }
} catch {
    Assert-Rig $false "robot-vm stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'robot-vm-stopped.png')
} finally {
    foreach ($rig in $all) { Stop-RigHard $rig }
    Complete-RigRun $Out
}

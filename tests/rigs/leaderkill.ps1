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
$idPort = 1103
$idStatus = 1106
$idMain = 1109
$idAddress = 1112
$mirrorProperty = '9B526E5C-C5B7-4FE6-B2E7-C4DDFC882998'
$cache = Join-Path $root 'cache'
$bin = Join-Path $root 'build\bin'

function Note($text) { Write-Rig "note: $text" }

function Wait-Until {
    param([scriptblock]$Condition, [double]$TimeoutSeconds = 15)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while ($watch.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        if (& $Condition) { return $true }
        Start-Sleep -Milliseconds 250
    }
    return $false
}

function New-Instance($definition, [string]$prefix) {
    $rig = New-Rig -Root (Join-Path $root 'rigs') -Name "$prefix-$($definition.name)" -Installer (Join-Path $cache $definition.installer) -Platform $definition.platform
    Add-RigComponent $rig (Join-Path $bin "$($definition.platform)\foo_unison_testdriver.dll")
    Add-RigComponent $rig (Join-Path $bin "$($definition.platform)\foo_unison.dll")
    Assert-Rig ((Start-Rig $rig) -ge 0) "$($rig.Name) started"
    Assert-Rig (Close-RigFirstRunDialog $rig) "$($rig.Name): closed the first-run appearance dialog"
    $rig | Add-Member -NotePropertyName Old -NotePropertyValue ($definition.name -eq '1.6.20')
    return $rig
}

function Get-Lists($rig) {
    $lists = New-Object System.Collections.Generic.List[object]
    $current = $null
    foreach ($line in (Invoke-Driver $rig 'dump' @($mirrorProperty) 120)) {
        if ($line.StartsWith("P`t")) {
            $parts = $line -split "`t"
            $current = [pscustomobject]@{ Index = [int]$parts[1]; Name = $parts[2]; Mirror = $false; Entries = New-Object System.Collections.Generic.List[string] }
            $lists.Add($current)
        } elseif ($line.StartsWith("X`t") -and $current) {
            $current.Mirror = $true
        } elseif ($line.StartsWith("E`t") -and $current) {
            $current.Entries.Add(($line -replace '\\\\', '\'))
        }
    }
    return ,$lists.ToArray()
}

function Get-Keys($lists, [string]$skip) {
    $keys = [string[]]@($lists | ForEach-Object { $_.Name + "`n" + ((@($_.Entries) | Where-Object { -not $skip -or -not $_.EndsWith($skip) }) -join "`n") })
    [Array]::Sort($keys, [StringComparer]::Ordinal)
    return ,$keys
}

function Get-Difference($main, $follower) {
    $expected = Get-Keys (Get-Lists $main) ''
    $mirrors = Get-Keys @((Get-Lists $follower) | Where-Object { $_.Mirror }) $follower.Mine
    if ($expected.Count -ne $mirrors.Count) { return "the leader has $($expected.Count) playlists, the follower mirrors $($mirrors.Count)" }
    for ($i = 0; $i -lt $expected.Count; $i++) {
        if ($expected[$i] -cne $mirrors[$i]) { return "differs at '$(($expected[$i] -split "`n")[0])' against '$(($mirrors[$i] -split "`n")[0])'" }
    }
    return ''
}

function Find-Index($rig, [string]$name) {
    foreach ($line in (Invoke-Driver $rig 'list' @() 30)) {
        $parts = $line -split "`t"
        if ($parts[0] -eq 'P' -and $parts[2] -ceq $name) { return [int]$parts[1] }
    }
    throw "no playlist $name on $($rig.Name)"
}

function Add-Set($rig, [string]$name, [int]$count) {
    $file = Join-Path $Out "$($rig.Name)-set.txt"
    $lines = for ($i = 0; $i -lt $count; $i++) { "file://D:\Music\Leaderkill\$name\{0:D5}.flac" -f $i }
    [IO.File]::WriteAllLines($file, [string[]]$lines, (New-Object Text.UTF8Encoding $false))
    $index = (Invoke-Driver $rig 'create' @($name))[0]
    if ($count -gt 0) { [void](Invoke-Driver $rig 'additemsfile' @("$index", 'end', $file) 120) }
}

function Restart-Leader($main, [string]$why) {
    Stop-RigHard $main
    Start-Sleep -Milliseconds 700
    Assert-Rig ((Start-Rig $main) -ge 0) "$($main.Name) started again after the kill ($why)"
}

function Test-All($main, $followers, [string]$what, [double]$timeout = 120) {
    foreach ($follower in $followers) {
        $difference = 'not compared'
        $synced = Wait-Until { $script:last = Get-Difference $main $follower; $script:last -eq '' } $timeout
        if (-not $synced) { $difference = $script:last }
        Assert-Rig $synced "${what}: $($follower.Name) is in step with the leader$(if (-not $synced) { ' - ' + $difference })"
        $lists = Get-Lists $follower
        $extra = @($lists | Where-Object { -not $_.Mirror -and $follower.Own -notcontains $_.Name } | ForEach-Object { "$($_.Name) ($($_.Entries.Count))" })
        Assert-Rig ($extra.Count -eq 0) "${what}: $($follower.Name) has no extra playlist ($($extra -join ', '))"
        $names = @($lists | Where-Object { $_.Mirror } | ForEach-Object { $_.Name } | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
        Assert-Rig ($names.Count -eq 0) "${what}: $($follower.Name) has no mirror twice ($($names -join ', '))"
        $mine = @($lists | Where-Object { @($_.Entries | Where-Object { $_.EndsWith($follower.Mine) }).Count -gt 0 })
        Assert-Rig ($mine.Count -eq 1 -and $mine[0].Mirror) "${what}: $($follower.Name) still holds its own track in its mirror"
        $own = @($lists | Where-Object { $_.Name -eq 'Mine' -and -not $_.Mirror })
        Assert-Rig ($own.Count -eq 1 -and $own[0].Entries.Count -eq 2) "${what}: $($follower.Name) still has its own playlist Mine untouched"
        Assert-Rig (-not $follower.Process.HasExited) "${what}: $($follower.Name) is still running"
        $console = @((Invoke-Driver $follower 'console' @('clear') 20) | Where-Object { $_ -like '*Unison*' } | ForEach-Object { ($_ -split "`t", 2)[1] })
        $changes = @($console | Where-Object { $_ -like '*changes from the leader*' -or $_ -like '*saved a backup*' -or $_ -like '*kept your changes*' -or $_ -like '*did not allow*' -or $_ -like '*decision*' })
        foreach ($line in $changes) { Note "${what}: $($follower.Name): $line" }
        $deleted = @($console | Where-Object { $_ -like '*changes from the leader*' -and $_ -match '\d+ deleted' })
        $saved = @($console | Where-Object { $_ -like '*before deleting mirrors*' })
        if ($deleted.Count -gt 0 -and $saved.Count -eq 0) { Note "${what}: $($follower.Name) deleted mirrors without a new backup (allowed only when the same content was saved before)" }
        $copies = @($console | Where-Object { $_ -like '*kept your changes*' })
        Assert-Rig ($copies.Count -eq 0) "${what}: $($follower.Name) made no local copy ($($copies -join '; '))"
    }
}

function Test-Leader($definition, [int]$port, $followerDefinitions) {
    Write-Rig "---- leader $($definition.name)"
    $main = New-Instance $definition 'lk-main'
    $followers = @()
    $all = @($main)
    try {
        foreach ($name in 'Rock', 'Jazz', 'Folk') { Add-Set $main $name 40 }
        Add-Set $main 'Big' 5000
        foreach ($letter in 'A', 'B', 'C', 'D', 'E') { Add-Set $main "Mid $letter" 60 }
        Add-Set $main ('M' + [char]0x00FC + 'sik ' + [char]0x65E5 + [char]0x672C) 12
        if ($main.Old) { [void](Invoke-Driver $main 'saveconfig' @() 30) }
        Assert-Rig (Open-UnisonPage $main) "$($main.Name): the page opens"
        Assert-Rig ((Set-PageChoice $main $idRole 1) -and (Set-PageText $main $idPort "$port") -and (Push-RigApply $main)) "$($main.Name): Leader applied"
        Assert-Rig (Wait-Until { (Get-PageText $main $idStatus) -like "Listening on port $port.*" } 30) "$($main.Name) listens: '$(Get-PageText $main $idStatus)'"
        Assert-Rig (Close-UnisonPage $main) "$($main.Name): the page closes"

        foreach ($fd in $followerDefinitions) {
            $follower = New-Instance $fd "lk-$($definition.name)"
            $follower | Add-Member -NotePropertyName Mine -NotePropertyValue "file://D:\Music\Mine\$($follower.Name).flac"
            $follower | Add-Member -NotePropertyName Own -NotePropertyValue @()
            $followers += $follower
            $all += $follower
            $own = (Invoke-Driver $follower 'create' @('Mine'))[0]
            [void](Invoke-Driver $follower 'additems' @("$own", 'end', "0`tfile://D:\Music\Mine\own 1.flac", "0`tfile://D:\Music\Mine\own 2.flac"))
            Assert-Rig (Open-UnisonPage $follower) "$($follower.Name): the page opens"
            $done = (Set-PageChoice $follower $idRole 2) -and (Set-PageChoice $follower $idMain 0) -and (Set-PageText $follower $idAddress "127.0.0.1:$port")
            Assert-Rig ($done -and (Push-RigApply $follower)) "$($follower.Name): Follower applied"
            Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
        }

        Write-Rig "-- $($definition.name): the leader is killed 1.5 s after the last follower started its first sync"
        Start-Sleep -Milliseconds 1500
        Restart-Leader $main 'first sync'
        foreach ($follower in $followers) {
            $synced = Wait-Until { (Get-Difference $main $follower) -eq '' } 150
            Assert-Rig $synced "first sync after a leader kill: $($follower.Name) is in step$(if (-not $synced) { ' - ' + (Get-Difference $main $follower) })"
            $follower.Own = @((Get-Lists $follower) | Where-Object { -not $_.Mirror } | ForEach-Object { $_.Name })
            $rock = Find-Index $follower 'Rock'
            [void](Invoke-Driver $follower 'additems' @("$rock", '3', "0`t$($follower.Mine)"))
            [void](Invoke-Driver $follower 'console' @('clear') 20)
        }
        Start-Sleep -Seconds 3
        foreach ($follower in $followers) {
            if ($follower.Old) { [void](Invoke-Driver $follower 'saveconfig' @() 30) }
            $copies = @((Get-Lists $follower) | Where-Object { $_.Name -like '*(local*' })
            Assert-Rig ($copies.Count -eq 0) "$($follower.Name): its own track in Rock is kept in the mirror"
        }
        Test-All $main $followers 'after the first sync'

        Write-Rig "-- $($definition.name): killed while idle"
        Restart-Leader $main 'idle'
        Test-All $main $followers 'idle kill'

        Write-Rig "-- $($definition.name): killed while 5,000 reversed tracks travel to the followers"
        [void](Invoke-Driver $main 'reverse' @("$(Find-Index $main 'Big')") 60)
        Start-Sleep -Milliseconds 2300
        Restart-Leader $main 'transfer'
        Test-All $main $followers 'kill during a transfer'

        Write-Rig "-- $($definition.name): edits the followers took, then killed 0.3 s after they were in step"
        $edited = [Diagnostics.Stopwatch]::StartNew()
        [void](Invoke-Driver $main 'create' @('New 1'))
        [void](Invoke-Driver $main 'additems' @("$(Find-Index $main 'New 1')", 'end', "0`tfile://D:\Music\New\1.flac"))
        [void](Invoke-Driver $main 'create' @('New 2'))
        [void](Invoke-Driver $main 'rename' @("$(Find-Index $main 'Mid C')", 'Mid C renamed'))
        [void](Invoke-Driver $main 'additems' @("$(Find-Index $main 'Mid D')", 'end', "0`tfile://D:\Music\New\added to D.flac"))
        [void](Invoke-Driver $main 'remove' @("$(Find-Index $main 'Mid E')"))
        $took = Wait-Until { @($followers | Where-Object { (Get-Difference $main $_) -ne '' }).Count -eq 0 } 60
        Assert-Rig $took "$($definition.name): every follower took the edits before the kill, $([math]::Round($edited.Elapsed.TotalSeconds, 1)) s after they were made"
        Start-Sleep -Milliseconds 300
        Restart-Leader $main 'after edits the followers took'
        $back = @((Get-Lists $main) | Where-Object { $_.Name -eq 'Mid E' -or $_.Name -eq 'Mid C' } | ForEach-Object { $_.Name })
        Note "$($definition.name): after the kill the leader has $(@((Get-Lists $main)).Count) playlists; back from before the edits: $($back -join ', ')"
        Test-All $main $followers 'kill after edits the followers took'

        Write-Rig "-- $($definition.name): edits, killed 0.2 s later, before anyone saw them"
        [void](Invoke-Driver $main 'create' @('Quick'))
        [void](Invoke-Driver $main 'remove' @("$(Find-Index $main 'Jazz')"))
        Start-Sleep -Milliseconds 200
        Restart-Leader $main 'right after edits'
        Test-All $main $followers 'kill right after edits'

        Write-Rig "-- $($definition.name): new playlists saved before the leader gave them ids, then killed"
        foreach ($n in 1, 2, 3) { Add-Set $main "Fresh $n" 5 }
        [void](Invoke-Driver $main 'saveconfig' @() 30)
        $fresh = Wait-Until { @($followers | Where-Object { (Get-Difference $main $_) -ne '' }).Count -eq 0 } 60
        Assert-Rig $fresh "$($definition.name): every follower has the three new playlists before the kill"
        Restart-Leader $main 'fresh ids'
        Test-All $main $followers 'kill after fresh ids'

        Write-Rig "-- $($definition.name): five kills in a row, one edit each"
        for ($k = 1; $k -le 5; $k++) {
            [void](Invoke-Driver $main 'additems' @("$(Find-Index $main 'Folk')", 'end', "0`tfile://D:\Music\Loop\$k.flac"))
            Start-Sleep -Milliseconds (400 * $k)
            Restart-Leader $main "loop $k"
            Start-Sleep -Milliseconds 1500
        }
        Test-All $main $followers 'after five kills in a row'

        foreach ($rig in $all) {
            $stopped = Stop-Rig $rig
            Assert-Rig $stopped.Clean "$($rig.Name) closes cleanly ($($stopped.Milliseconds) ms, exit code $($stopped.ExitCode))"
            Assert-Rig ((Get-RigCrashReports $rig).Count -eq 0) "$($rig.Name): no crash report"
        }
    } finally {
        foreach ($rig in $all) { Stop-RigHard $rig }
    }
}

$followerDefinitions = @(
    @{ name = '1.6.20'; installer = 'foobar2000_v1.6.20.exe'; platform = 'Win32' },
    @{ name = '2.26.3-x86'; installer = 'foobar2000_v2.26.3.exe'; platform = 'Win32' },
    @{ name = '2.26.3-x64'; installer = 'foobar2000-x64_v2.26.3.exe'; platform = 'x64' }
)
try {
    $port = 48201
    foreach ($definition in $followerDefinitions) {
        if ($Only -and $definition.name -notlike "*$Only*") { continue }
        try {
            Test-Leader $definition $port $followerDefinitions
        } catch {
            Assert-Rig $false "leader $($definition.name) stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
            Save-RigScreenshot (Join-Path $Out "leaderkill-$($definition.name)-stopped.png")
            Get-Process foobar2000 -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith((Join-Path $root 'rigs')) } | Stop-Process -Force
        }
        $port += 10
    }
} catch {
    Assert-Rig $false "scenario stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
} finally {
    Complete-RigRun $Out
}

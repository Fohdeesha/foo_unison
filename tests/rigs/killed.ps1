#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [int]$Rounds = 24,
    [int]$Seed = 0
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
$port = 48171
if ($Seed -eq 0) { $Seed = Get-Random -Minimum 1 -Maximum 1000000 }
$random = New-Object System.Random $Seed

function Note($text) { Write-Rig "note: $text" }

function New-Instance([string]$name, [string]$installer, [string]$platform) {
    $rig = New-Rig -Root (Join-Path $root 'rigs') -Name $name -Installer (Join-Path $cache $installer) -Platform $platform
    Add-RigComponent $rig (Join-Path $bin "$platform\foo_unison_testdriver.dll")
    Add-RigComponent $rig (Join-Path $bin "$platform\foo_unison.dll")
    Assert-Rig ((Start-Rig $rig) -ge 0) "$name started"
    Assert-Rig (Close-RigFirstRunDialog $rig) "${name}: closed the first-run appearance dialog"
    return $rig
}

function Enter-Role($rig, [int]$role, [string]$address) {
    Assert-Rig (Open-UnisonPage $rig) "$($rig.Name): the Unison page opens"
    $done = (Set-PageChoice $rig $idRole $role)
    if ($role -eq 1) { $done = (Set-PageText $rig $idPort "$port") -and $done }
    if ($role -eq 2) {
        $done = (Set-PageChoice $rig $idMain 0) -and $done
        $done = (Set-PageText $rig $idAddress $address) -and $done
    }
    Assert-Rig ($done -and (Push-RigApply $rig)) "$($rig.Name): role $role applied"
    if ($role -eq 1) { Assert-Rig (Wait-RigUntil { (Get-PageText $rig $idStatus) -like "Listening on port $port.*" } 30) "$($rig.Name) listens: '$(Get-PageText $rig $idStatus)'" }
    Assert-Rig (Close-UnisonPage $rig) "$($rig.Name): the page closes"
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

function Test-Synced($main, $follower) {
    $expected = Get-Keys @((Get-Lists $main) | Where-Object { $_.Name -ne 'Small 3' }) ''
    $mirrors = Get-Keys @((Get-Lists $follower) | Where-Object { $_.Mirror -and $_.Name -ne 'Small 3' }) $follower.Mine
    return (($expected -join "`r") -ceq ($mirrors -join "`r"))
}

function Wait-Synced($main, $follower, [double]$seconds) {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while ($watch.Elapsed.TotalSeconds -lt $seconds) {
        if (Test-Synced $main $follower) { return $true }
        Start-Sleep -Milliseconds 300
    }
    return $false
}

function Add-Set($rig, [string]$name, [int]$count, [int]$offset) {
    $file = Join-Path $Out "$($rig.Name)-set.txt"
    $lines = for ($i = 0; $i -lt $count; $i++) { "file://D:\Music\Killed\$name\{0:D5} Song {1:D7}.flac" -f ($i + 1), ($offset + $i) }
    [IO.File]::WriteAllLines($file, [string[]]$lines, (New-Object Text.UTF8Encoding $false))
    $index = (Invoke-Driver $rig 'create' @($name))[0]
    [void](Invoke-Driver $rig 'additemsfile' @($index, 'end', $file) 120)
    return [int]$index
}

function Get-Copies($rig) {
    return ,@((Get-Lists $rig) | Where-Object { -not $_.Mirror -and $_.Name -like '*(local*' } | ForEach-Object { "$($_.Name) ($($_.Entries.Count) tracks)" })
}

function Test-MineThere($rig) {
    return @((Get-Lists $rig) | Where-Object { @($_.Entries | Where-Object { $_.EndsWith($rig.Mine) }).Count -gt 0 }).Count -gt 0
}

function Edit-Leader($main, [int]$round, [int[]]$bigs, [int[]]$smalls) {
    $done = New-Object System.Collections.Generic.List[string]
    $edits = 1 + $random.Next(3)
    for ($e = 0; $e -lt $edits; $e++) {
        $big = $bigs[$random.Next(4)]
        switch ($random.Next(6)) {
            0 { [void](Invoke-Driver $main 'reverse' @("$big") 60); $done.Add("reverse Big $big") }
            1 {
                $file = Join-Path $Out 'leader-append.txt'
                $lines = for ($i = 0; $i -lt 400; $i++) { "file://D:\Music\Killed\Round $round\{0:D4}.flac" -f ($e * 1000 + $i) }
                [IO.File]::WriteAllLines($file, [string[]]$lines, (New-Object Text.UTF8Encoding $false))
                [void](Invoke-Driver $main 'additemsfile' @("$big", 'end', $file) 60)
                $done.Add("append 400 to Big $big")
            }
            2 { [void](Invoke-Driver $main 'removeitems' @("$big", "$($random.Next(200))", "$(50 + $random.Next(300))") 60); $done.Add("remove from Big $big") }
            3 { [void](Invoke-Driver $main 'moveitem' @("$big", "$($random.Next(100))", "$(1000 + $random.Next(500))") 60); $done.Add("move in Big $big") }
            4 { $small = $smalls[1 + $random.Next(2)]; [void](Invoke-Driver $main 'rename' @("$small", "Small $round-$e")) ; $done.Add("rename playlist $small") }
            default { $small = $smalls[$random.Next(4)]; [void](Invoke-Driver $main 'additems' @("$small", 'end', "0`tfile://D:\Music\Killed\Small add $round-$e.flac")); $done.Add("add to playlist $small") }
        }
    }
    return ($done -join ', ')
}

$main = $null
$followers = @()
try {
    Note "seed $Seed"
    $main = New-Instance 'killed-main' 'foobar2000-x64_v2.26.3.exe' 'x64'
    $bigs = @(0..3 | ForEach-Object { Add-Set $main "Big $_" 2500 ($_ * 10000) })
    $smalls = @(0..3 | ForEach-Object { Add-Set $main "Small $_" 30 (90000 + $_ * 100) })
    Note "leader playlists: big at $($bigs -join ','), small at $($smalls -join ',')"
    Enter-Role $main 1 ''

    $definitions = @(
        @{ name = 'killed-2x64'; installer = 'foobar2000-x64_v2.26.3.exe'; platform = 'x64' },
        @{ name = 'killed-2x86'; installer = 'foobar2000_v2.26.3.exe'; platform = 'Win32' },
        @{ name = 'killed-1620'; installer = 'foobar2000_v1.6.20.exe'; platform = 'Win32' }
    )
    foreach ($definition in $definitions) {
        $rig = New-Instance $definition.name $definition.installer $definition.platform
        $rig | Add-Member -NotePropertyName Mine -NotePropertyValue "file://D:\Mine\$($definition.name).flac"
        $rig | Add-Member -NotePropertyName Old -NotePropertyValue ($definition.name -like '*1620*')
        Enter-Role $rig 2 "127.0.0.1:$port"
        $followers += $rig
    }
    foreach ($follower in $followers) { Assert-Rig (Wait-Synced $main $follower 120) "$($follower.Name) mirrors the leader" }

    foreach ($follower in $followers) {
        $small = @((Get-Lists $follower) | Where-Object { $_.Mirror -and $_.Name -eq 'Small 0' })
        Assert-Rig ($small.Count -eq 1) "$($follower.Name) has one mirror of Small 0"
        [void](Invoke-Driver $follower 'additems' @("$($small[0].Index)", '5', "0`t$($follower.Mine)"))
    }
    Start-Sleep -Seconds 4
    foreach ($follower in $followers) {
        $copies = Get-Copies $follower
        Assert-Rig ($copies.Count -eq 0) "$($follower.Name) keeps a track added to a mirror without a copy ($($copies -join ', '))"
        Assert-Rig (Test-MineThere $follower) "$($follower.Name) holds the added track"
        $gone = @((Get-Lists $follower) | Where-Object { $_.Mirror -and $_.Name -eq 'Small 3' })
        Assert-Rig ($gone.Count -eq 1) "$($follower.Name) has one mirror of Small 3 to delete"
        [void](Invoke-Driver $follower 'remove' @("$($gone[0].Index)"))
        if ($follower.Old) { [void](Invoke-Driver $follower 'saveconfig' @() 30) }
    }
    Start-Sleep -Seconds 12
    foreach ($follower in $followers) {
        Assert-Rig (@((Get-Lists $follower) | Where-Object { $_.Name -eq 'Small 3' }).Count -eq 0) "$($follower.Name): the mirror of Small 3 deleted here stays gone before any kill"
        [void](Invoke-Driver $follower 'console' @('clear') 20)
    }

    $spurious = 0
    for ($round = 1; $round -le $Rounds; $round++) {
        $what = Edit-Leader $main $round $bigs $smalls
        $plan = @($followers | ForEach-Object { [pscustomobject]@{ Rig = $_; Delay = 900 + $random.Next(3600) } } | Sort-Object Delay)
        $waited = 0
        foreach ($item in $plan) {
            Start-Sleep -Milliseconds ($item.Delay - $waited)
            $waited = $item.Delay
            Stop-RigHard $item.Rig
        }
        $delays = ($plan | ForEach-Object { "$($_.Rig.Name) $($_.Delay) ms" }) -join ', '
        foreach ($follower in $followers) { Assert-Rig ((Start-Rig $follower) -ge 0) "round ${round}: $($follower.Name) started again" }
        foreach ($follower in $followers) {
            $synced = Wait-Synced $main $follower 90
            Assert-Rig $synced "round ${round}: $($follower.Name) is in step again after being killed ($what; $delays)"
            $copies = Get-Copies $follower
            if ($copies.Count -gt 0) {
                $spurious++
                Note "round ${round}: $($follower.Name) has copies after the kill: $($copies -join ', ')"
                foreach ($line in (Invoke-Driver $follower 'console' @() 20)) { if ($line -like '*Unison*') { Note "  $($follower.Name) console: $line" } }
            }
            Assert-Rig ($copies.Count -eq 0) "round ${round}: $($follower.Name) made no local copy because of the kill ($what; $delays)"
            Assert-Rig (Test-MineThere $follower) "round ${round}: $($follower.Name) still holds the track added to its mirror"
            $back = @((Get-Lists $follower) | Where-Object { $_.Name -eq 'Small 3' })
            Assert-Rig ($back.Count -eq 0) "round ${round}: $($follower.Name): the mirror deleted here before the kills stays gone ($($back.Count) back)"
            $console = @((Invoke-Driver $follower 'console' @('clear') 20) | Where-Object { $_ -like '*Unison*' })
            $again = @($console | Where-Object { $_ -like '*before following*' })
            if ($again.Count -gt 0) { Note "round ${round}: $($follower.Name) saved another 'before following' backup after the kill" }
            Assert-Rig ($again.Count -eq 0) "round ${round}: $($follower.Name) remembers it already saved its first backup"
            if ($copies.Count -gt 0) {
                foreach ($list in @((Get-Lists $follower) | Where-Object { -not $_.Mirror -and $_.Name -like '*(local*' } | Sort-Object Index -Descending)) { [void](Invoke-Driver $follower 'remove' @("$($list.Index)")) }
            }
        }
    }
    Note "spurious copies after $Rounds rounds of kills: $spurious"

    foreach ($rig in @($followers) + @($main)) {
        $stopped = Stop-Rig $rig
        Assert-Rig $stopped.Clean "$($rig.Name) closed cleanly ($($stopped.Milliseconds) ms)"
        Assert-Rig ((Get-RigCrashReports $rig).Count -eq 0) "$($rig.Name) wrote no crash report"
    }
} catch {
    Assert-Rig $false "scenario stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'killed-stopped.png')
} finally {
    foreach ($rig in @($followers) + @($main)) { if ($rig) { Stop-RigHard $rig } }
    Complete-RigRun $Out
}

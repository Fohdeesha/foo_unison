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
$idTags = 1114
$verboseSetting = '7DF7D1C7-817A-48C9-A46E-56A21FCE0A0B'
$mirrorProperty = '9B526E5C-C5B7-4FE6-B2E7-C4DDFC882998'
$cache = Join-Path $root 'cache'
$bin = Join-Path $root 'build\bin'

function Note($text) { Write-Rig "note: $text" }

function New-TestRig($definition, [string]$name) {
    $rig = New-Rig -Root (Join-Path $root 'rigs') -Name $name -Installer (Join-Path $cache $definition.installer) -Platform $definition.platform
    Add-RigComponent $rig (Join-Path $bin "$($definition.platform)\foo_unison_testdriver.dll")
    Add-RigComponent $rig (Join-Path $bin "$($definition.platform)\foo_unison.dll")
    Assert-Rig ((Start-Rig $rig) -ge 0) "$name started"
    Assert-Rig (Close-RigFirstRunDialog $rig) "${name}: closed the first-run appearance dialog"
    [void](Invoke-Driver $rig 'advconfig' @($verboseSetting, '1'))
    return $rig
}

function Add-Lists($rig, [int]$playlists, [int]$each) {
    for ($p = 0; $p -lt $playlists; $p++) {
        $file = Join-Path $Out "$($rig.Name)-list.txt"
        $lines = for ($i = 0; $i -lt $each; $i++) { 'file://D:\Music\Set {0:D2}\Disc {1}\{2:D5} Song {3:D7}.flac' -f $p, ($i % 9 + 1), ($i + 1), ($p * 100000 + $i) }
        [IO.File]::WriteAllLines($file, [string[]]$lines, (New-Object Text.UTF8Encoding $false))
        $index = (Invoke-Driver $rig 'create' @(('Set {0:D2}' -f $p)))[0]
        [void](Invoke-Driver $rig 'additemsfile' @($index, 'end', $file) 120)
    }
}

function Get-Lists($rig) {
    $lists = New-Object System.Collections.Generic.List[object]
    $current = $null
    $lines = Invoke-Driver $rig 'dump' @($mirrorProperty) 120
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

function Get-Expected($list) {
    if ($script:keptOut.ContainsKey($list.Name)) {
        $gone = $script:keptOut[$list.Name]
        return [pscustomobject]@{ Name = $list.Name; Mirror = $list.Mirror; Entries = @($list.Entries | Where-Object { $_ -cne $gone }) }
    }
    if ($script:ownOrder -ccontains $list.Name) {
        $sorted = [string[]]@($list.Entries)
        [Array]::Sort($sorted, [StringComparer]::Ordinal)
        return [pscustomobject]@{ Name = $list.Name; Mirror = $list.Mirror; Entries = $sorted }
    }
    return $list
}

function Get-FollowerDifference($main, $follower) {
    $shared = @((Get-Lists $main) | ForEach-Object { Get-Expected $_ })
    $lists = @((Get-Lists $follower) | ForEach-Object { if ($_.Mirror -and $script:ownOrder -ccontains $_.Name) { $sorted = [string[]]@($_.Entries); [Array]::Sort($sorted, [StringComparer]::Ordinal); [pscustomobject]@{ Name = $_.Name; Mirror = $true; Entries = $sorted } } else { $_ } })
    return (Get-RigFollowerDifference -Shared $shared -Own $follower.Own -Lists $lists -OwnMayBeAdopted)
}

function Read-Steps($rig, [string]$label) {
    $lines = @((Invoke-Driver $rig 'console' @('clear')) | Where-Object { $_ -like "L`t*a step took*" } | ForEach-Object { ($_ -split "`t", 2)[1] -replace '^.*Unison: ', '' })
    $longest = 0
    foreach ($line in $lines) { if ($line -match 'a step took (\d+) ms') { $longest = [math]::Max($longest, [int]$Matches[1]) } }
    Note "${label}: $($lines.Count) steps of 15 ms or more on $($rig.Name), the longest $longest ms"
    $lines | Sort-Object { if ($_ -match 'took (\d+) ms') { -[int]$Matches[1] } else { 0 } } | Select-Object -First 4 | ForEach-Object { Note "    $_" }
    return $longest
}

function Get-Index($rig, [string]$name) {
    foreach ($line in (Invoke-Driver $rig 'list')) {
        if ($line.StartsWith("P`t")) {
            $parts = $line -split "`t"
            if ($parts[2] -ceq $name) { return $parts[1] }
        }
    }
    throw "no playlist $name on $($rig.Name)"
}

function Get-Count($rig, [string]$name) {
    foreach ($line in (Invoke-Driver $rig 'list')) {
        if ($line.StartsWith("P`t")) {
            $parts = $line -split "`t"
            if ($parts[2] -ceq $name) { return [int]$parts[3] }
        }
    }
    return -1
}

function Measure-Edit($main, $follower, [string]$label, [scriptblock]$edit, [int]$waitSeconds) {
    [void](Invoke-Driver $main 'console' @('clear'))
    [void](Invoke-Driver $follower 'console' @('clear'))
    [void](Invoke-Driver $follower 'stall' @('start'))
    [void](Invoke-Driver $main 'stall' @('start'))
    & $edit
    Start-Sleep -Seconds $waitSeconds
    $followerPause = ((Invoke-Driver $follower 'stall' @('stop'))[0] -split "`t")[1]
    $mainPause = ((Invoke-Driver $main 'stall' @('stop'))[0] -split "`t")[1]
    Note "${label}: longest pause of the main thread $followerPause ms on the follower, $mainPause ms on the leader (which includes the edit itself)"
    [void](Read-Steps $follower $label)
    [void](Read-Steps $main $label)
    $difference = Get-FollowerDifference $main $follower
    Assert-Rig ($difference -eq '') "${label}: the follower's mirrors hold the leader's playlists entry for entry and in order$(if ($script:ownOrder.Count -gt 0) { " ($($script:ownOrder -join ', ') in an order of its own, compared as sets)" })$(if ($script:keptOut.Count -gt 0) { " ($(@($script:keptOut.Keys) -join ', ') without the track kept out)" }), none twice, and besides them only its own playlists$(if ($difference) { ' - ' + $difference })"
}

function Test-Host($definition, [int]$port) {
    Write-Rig "---- $($definition.name)"
    $main = New-TestRig $definition "budget-main-$($definition.name)"
    $follower = New-TestRig $definition "budget-follower-$($definition.name)"
    try {
        $script:ownOrder = @()
        $script:keptOut = @{}
        Add-Lists $main 6 20000
        Assert-Rig (Open-UnisonPage $main) 'the main page opens'
        Assert-Rig ((Set-PageChoice $main $idRole 1) -and (Set-PageText $main $idPort "$port") -and (Push-RigApply $main)) 'main role applied'
        Assert-Rig (Wait-RigUntil { (Get-PageText $main $idStatus) -like "Listening on port $port.*" } 30) "listening: '$(Get-PageText $main $idStatus)'"
        Assert-Rig (Close-UnisonPage $main) "$($main.Name): the page closes"
        [void](Read-Steps $main 'reading 6 playlists of 20,000 tracks when the role starts')

        $follower | Add-Member -NotePropertyName Own -NotePropertyValue (Get-Lists $follower) -Force
        Measure-Edit $main $follower 'first sync of 120,000 tracks' {
            Assert-Rig (Open-UnisonPage $follower) 'the follower page opens'
            Assert-Rig ((Set-PageChoice $follower $idRole 2) -and (Set-PageChoice $follower $idMain 0) -and (Set-PageText $follower $idAddress "127.0.0.1:$port") -and (Push-RigApply $follower)) 'follower role applied'
            Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
        } 25
        Measure-Edit $main $follower 'one track appended to a playlist of 20,000' { [void](Invoke-Driver $main 'additems' @('1', 'end', "0`tfile://D:\Music\appended.flac")) } 8
        Measure-Edit $main $follower 'one track removed from the middle of 20,000' { [void](Invoke-Driver $main 'removeitems' @('2', '10000', '1')) } 8
        Measure-Edit $main $follower '20,000 tracks reversed' { [void](Invoke-Driver $main 'reverse' @('3') 60) } 12

        Assert-Rig (Open-UnisonPage $follower) 'the follower page opens'
        Assert-Rig (([RigWindows]::SetChecked([uint32]$follower.Process.Id, 'Preferences', $idTags, $false)) -and (Push-RigApply $follower)) 'reading tags in the background switched off'
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
        Start-Sleep -Seconds 6
        Measure-Edit $main $follower '20,000 tracks reversed, tag reading off' { [void](Invoke-Driver $main 'reverse' @('4') 60) } 12

        $script:ownOrder = @('Set 05')
        Measure-Edit $main $follower 'a track moved in a mirror of 20,000 on the follower, kept' { [void](Invoke-Driver $follower 'moveitem' @((Get-Index $follower 'Set 05'), '19999', '0')) } 6
        Measure-Edit $main $follower 'one track appended on the leader to a mirror of 20,000 with its own order' { [void](Invoke-Driver $main 'additems' @((Get-Index $main 'Set 05'), 'end', "0`tfile://D:\Music\appended to own order.flac")) } 8
        Measure-Edit $main $follower '20,000 tracks reversed on the leader, the follower keeps its own order' { [void](Invoke-Driver $main 'reverse' @((Get-Index $main 'Set 05')) 60) } 12
        $set04 = @((Get-Lists $follower) | Where-Object { $_.Name -ceq 'Set 04' -and $_.Mirror })
        Assert-Rig ($set04.Count -eq 1 -and $set04[0].Entries.Count -gt 5000) "the follower has one mirror Set 04 with more than 5,000 tracks ($($set04.Count))"
        if ($set04.Count -eq 1 -and $set04[0].Entries.Count -gt 5000) { $script:keptOut['Set 04'] = $set04[0].Entries[5000] }
        Measure-Edit $main $follower 'a track removed from a mirror of 20,000 on the follower, kept' { [void](Invoke-Driver $follower 'removeitems' @((Get-Index $follower 'Set 04'), '5000', '1')) } 6
        Measure-Edit $main $follower 'one track appended on the leader to a mirror of 20,000 with a track kept out' { [void](Invoke-Driver $main 'additems' @((Get-Index $main 'Set 04'), 'end', "0`tfile://D:\Music\appended past a removal.flac")) } 8
        $lists = Get-Lists $follower
        $copies = Compare-RigLists $follower.Own @($lists | Where-Object { -not $_.Mirror }) -MayBeGone ([string[]]@($lists | Where-Object { $_.Mirror } | ForEach-Object { $_.Name }))
        Assert-Rig ($copies -eq '') "kept changes on mirrors of 20,000: no local copy was made and no other playlist appeared beside the mirrors$(if ($copies) { ' - ' + $copies })"
        Assert-Rig ((Get-Count $follower 'Set 05') -eq (Get-Count $main 'Set 05')) "the mirror with its own order has the leader's track count ($(Get-Count $follower 'Set 05') and $(Get-Count $main 'Set 05'))"
        Assert-Rig ((Get-Count $follower 'Set 04') -eq (Get-Count $main 'Set 04') - 1) "the mirror with a track kept out has one track fewer than the leader ($(Get-Count $follower 'Set 04') and $(Get-Count $main 'Set 04'))"

        $before = @{ main = (Get-Process -Id $main.Process.Id).TotalProcessorTime.TotalMilliseconds; follower = (Get-Process -Id $follower.Process.Id).TotalProcessorTime.TotalMilliseconds }
        [void](Invoke-Driver $main 'console' @('clear'))
        [void](Invoke-Driver $follower 'console' @('clear'))
        Start-Sleep -Seconds 120
        $mainUsed = [math]::Round((Get-Process -Id $main.Process.Id).TotalProcessorTime.TotalMilliseconds - $before.main)
        $followerUsed = [math]::Round((Get-Process -Id $follower.Process.Id).TotalProcessorTime.TotalMilliseconds - $before.follower)
        $mainLines = @((Invoke-Driver $main 'console') | Where-Object { $_ -like "L`t*" }).Count
        $followerLines = @((Invoke-Driver $follower 'console') | Where-Object { $_ -like "L`t*" }).Count
        Note "two idle minutes while connected: processor time $mainUsed ms on the leader and $followerUsed ms on the follower; console lines $mainLines and $followerLines"
        Assert-Rig ($mainUsed -lt 500 -and $followerUsed -lt 500) 'connected and idle, both use under half a second of processor time in two minutes'

        foreach ($rig in @($follower, $main)) {
            $stopped = Stop-Rig $rig
            Assert-Rig $stopped.Clean "$($rig.Name) closes cleanly ($($stopped.Milliseconds) ms, exit code $($stopped.ExitCode))"
            Assert-Rig ((Get-RigCrashReports $rig).Count -eq 0) "$($rig.Name): no crash report"
        }
    } finally {
        Stop-RigHard $main
        Stop-RigHard $follower
    }
}

try {
    $definitions = @(
        @{ name = '1.6.20'; installer = 'foobar2000_v1.6.20.exe'; platform = 'Win32' },
        @{ name = '2.26.3-x64'; installer = 'foobar2000-x64_v2.26.3.exe'; platform = 'x64' }
    )
    $port = 47971
    foreach ($definition in $definitions) {
        if ($Only -and $definition.name -notlike "*$Only*") { continue }
        try {
            Test-Host $definition $port
        } catch {
            Assert-Rig $false "$($definition.name) stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
            Get-Process foobar2000 -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith((Join-Path $root 'rigs')) } | Stop-Process -Force
        }
        $port += 10
    }
} catch {
    Assert-Rig $false "scenario stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
} finally {
    Complete-RigRun $Out
}

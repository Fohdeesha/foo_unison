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
$idReturn = 1113
$idDecisions = 1116
$idClashList = 1201
$idKeep = 1202
$idReplace = 1203
$idSkip = 1204
$idDeleteText = 1205
$idDeleteYes = 1206
$idDeleteNo = 1207
$idSkippedList = 1208
$idAgain = 1209
$decisions = 'Unison: playlists waiting'
$mirrorProperty = '9B526E5C-C5B7-4FE6-B2E7-C4DDFC882998'
$ignored = @('selection', 'library viewer selection')
$cache = Join-Path $root 'cache'
$bin = Join-Path $root 'build\bin'

function Note($text) { Write-Rig "note: $text" }

function New-TestRig($definition, [string]$name) {
    $rig = New-Rig -Root (Join-Path $root 'rigs') -Name $name -Installer (Join-Path $cache $definition.installer) -Platform $definition.platform
    Add-RigComponent $rig (Join-Path $bin "$($definition.platform)\foo_unison_testdriver.dll")
    Add-RigComponent $rig (Join-Path $bin "$($definition.platform)\foo_unison.dll")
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
            $current = [pscustomobject]@{ Name = $parts[2]; Flags = $parts[4]; Mirror = $false; Entries = New-Object System.Collections.Generic.List[string] }
            $lists.Add($current)
        } elseif ($line.StartsWith("X`t") -and $current) {
            $current.Mirror = $true
        } elseif ($line.StartsWith("E`t") -and $current) {
            $current.Entries.Add($line)
        }
    }
    return ,$lists.ToArray()
}

function Get-Lists($rig) {
    return ,(Read-Lists (Invoke-Driver $rig 'dump' @($mirrorProperty) 120))
}

function Get-Keys($lists) {
    $keys = [string[]]@($lists | ForEach-Object { $_.Name + "`n" + ($_.Entries -join "`n") })
    [Array]::Sort($keys, [StringComparer]::Ordinal)
    return ,$keys
}

function Wait-Synced($main, $follower, [double]$seconds, [string[]]$except = @()) {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $expected = Get-Keys @((Get-Lists $main) | Where-Object { $ignored -notcontains $_.Name.ToLowerInvariant() -and $except -notcontains $_.Name })
    while ($watch.Elapsed.TotalSeconds -lt $seconds) {
        $mirrors = Get-Keys @((Get-Lists $follower) | Where-Object { $_.Mirror })
        if (($expected -join "`r") -ceq ($mirrors -join "`r")) { return $true }
        Start-Sleep -Milliseconds 300
    }
    return $false
}

function Add-Playlist($rig, [string]$name, [string[]]$paths) {
    $index = (Invoke-Driver $rig 'create' @($name))[0]
    if ($paths.Count -gt 0) {
        $entries = $paths | ForEach-Object { "0`t$_" }
        [void](Invoke-Driver $rig 'additems' (@($index, 'end') + $entries))
    }
    return $index
}

function Find-Index($rig, [string]$name, [bool]$mirror = $true) {
    $lists = Get-Lists $rig
    for ($i = 0; $i -lt $lists.Count; $i++) {
        if ($lists[$i].Name -ceq $name -and $lists[$i].Mirror -eq $mirror) { return $i }
    }
    return -1
}

function Find-Named($rig, [string]$name) {
    return ,@((Get-Lists $rig) | Where-Object { $_.Name -ceq $name })
}

function Tracks([string]$folder, [int]$count) {
    return @(1..$count | ForEach-Object { "file://D:\Music\$folder\{0:D2}.flac" -f $_ })
}

function Open-Decisions($rig) {
    Assert-Rig (Open-UnisonPage $rig) "$($rig.Name): the Unison page opens"
    Assert-Rig (Push-WindowButton $rig 'Preferences' $idDecisions) "$($rig.Name): Decisions pressed"
    $shown = Wait-RigUntil { (Get-ListCount $rig $decisions $idClashList) -ge 0 } 10
    Assert-Rig $shown "$($rig.Name): the decisions window opened"
    [void](Close-UnisonPage $rig)
}

function Close-Decisions($rig) {
    [void](Invoke-RigButton $rig $decisions 'Close')
    return (Wait-RigUntil { (Get-ListCount $rig $decisions $idClashList) -lt 0 } 5)
}

function Set-SplitOnEveryEdit($rig) {
    $id = [uint32]$rig.Process.Id
    $options = 'Unison: mirror options'
    if (-not ([RigWindows]::ClickButton($id, 'Preferences', 'Mirror options'))) { return $false }
    if (-not (Wait-RigUntil { [RigWindows]::FindWindow($id, $options) -ne [IntPtr]::Zero } 10)) { return $false }
    $unchecked = $true
    foreach ($control in 1301, 1302, 1303) { $unchecked = [RigWindows]::SetChecked($id, $options, $control, $false) -and $unchecked }
    $closed = [RigWindows]::ClickButton($id, $options, 'OK') -and (Wait-RigUntil { [RigWindows]::FindWindow($id, $options) -eq [IntPtr]::Zero } 10)
    return ($unchecked -and $closed)
}

function Get-FollowerStatus($rig) {
    Assert-Rig (Open-UnisonPage $rig) "$($rig.Name): the Unison page opens"
    $text = Get-PageText $rig $idStatus
    [void](Close-UnisonPage $rig)
    return $text
}

function Test-Pair($definition, [int]$port) {
    Write-Rig "---- $($definition.name)"
    $main = New-TestRig $definition.main "decide-main-$($definition.name)"
    $follower = New-TestRig $definition.follower "decide-follower-$($definition.name)"
    try {
        [void](Add-Playlist $main 'Rock' (Tracks 'Rock' 3))
        [void](Add-Playlist $main 'Jazz' (Tracks 'Jazz' 4))
        [void](Add-Playlist $main 'Same' (Tracks 'Same' 2))
        foreach ($letter in 'A', 'B', 'C') { [void](Add-Playlist $main "Clash $letter" (Tracks "Clash $letter main" 3)) }
        foreach ($n in 1..6) { [void](Add-Playlist $main "Del $n" (Tracks "Del $n" 2)) }
        foreach ($n in 1..4) { [void](Add-Playlist $main "Few $n" (Tracks "Few $n" 2)) }
        foreach ($n in 1..12) { [void](Add-Playlist $main ('Keep {0:D2}' -f $n) (Tracks "Keep $n" 3)) }
        [void](Add-Playlist $follower 'Same' (Tracks 'Same' 2))
        foreach ($letter in 'A', 'B', 'C') { [void](Add-Playlist $follower "Clash $letter" (Tracks "Clash $letter mine" 1)) }
        [void](Add-Playlist $follower 'Mine' (Tracks 'Mine' 2))

        Assert-Rig (Open-UnisonPage $main) 'the main page opens'
        Assert-Rig ((Set-PageChoice $main $idRole 1) -and (Set-PageText $main $idPort "$port") -and (Push-RigApply $main)) 'main role applied'
        Assert-Rig (Wait-RigUntil { (Get-PageText $main $idStatus) -like "Listening on port $port.*" } 30) "listening: '$(Get-PageText $main $idStatus)'"
        [void](Close-UnisonPage $main)
        Assert-Rig (Open-UnisonPage $follower) 'the follower page opens'
        Assert-Rig ((Set-PageChoice $follower $idRole 2) -and (Set-PageChoice $follower $idMain 0) -and (Set-PageText $follower $idAddress "127.0.0.1:$port")) 'follower role chosen'
        Assert-Rig (Set-SplitOnEveryEdit $follower) 'mirror options: moving, removing and adding tracks all split a mirror off, as this scenario tests'
        Assert-Rig (Push-RigApply $follower) 'follower role applied'

        $clashNames = @('Clash A', 'Clash B', 'Clash C')
        Assert-Rig (Wait-Synced $main $follower 60 $clashNames) 'everything without a clash is mirrored'
        $same = Find-Named $follower 'Same'
        Assert-Rig ($same.Count -eq 1 -and $same[0].Mirror) 'an identical playlist of the same name became the mirror, without a question and without a second copy'
        foreach ($name in $clashNames) {
            $found = Find-Named $follower $name
            Assert-Rig ($found.Count -eq 1 -and -not $found[0].Mirror -and $found[0].Entries.Count -eq 1) "'$name' with other tracks is left exactly as it was"
        }
        Assert-Rig (Wait-RigUntil { (Get-PageText $follower $idStatus) -like '*Waiting for your decision: 3.*' } 10) "the page says three decisions are waiting: '$(Get-PageText $follower $idStatus)'"
        Save-RigWindowShot $follower 'Preferences' (Join-Path $Out "$($definition.name)-page-waiting.png")
        [void](Close-UnisonPage $follower)

        Open-Decisions $follower
        Save-RigWindowShot $follower $decisions (Join-Path $Out "$($definition.name)-decisions.png")
        Assert-Rig ((Get-ListCount $follower $decisions $idClashList) -eq 3) 'the window lists three clashes'
        Assert-Rig ((Select-ListItem $follower $decisions $idClashList 0) -and (Push-WindowButton $follower $decisions $idKeep)) 'Clash A: keep mine as a local copy'
        Assert-Rig (Wait-RigUntil { (Find-Named $follower 'Clash A (local)').Count -eq 1 } 15) 'my playlist is now "Clash A (local)"'
        Assert-Rig (Wait-Synced $main $follower 20 @('Clash B', 'Clash C')) 'and a mirror took the name Clash A'
        $local = Find-Named $follower 'Clash A (local)'
        Assert-Rig ($local.Count -eq 1 -and -not $local[0].Mirror -and $local[0].Entries.Count -eq 1) 'the local copy kept my one track'

        Assert-Rig ((Get-ListCount $follower $decisions $idClashList) -eq 2) 'two clashes left'
        Assert-Rig ((Select-ListItem $follower $decisions $idClashList 0) -and (Push-WindowButton $follower $decisions $idReplace)) 'Clash B: replace mine'
        Assert-Rig (Wait-Synced $main $follower 20 @('Clash C')) 'my Clash B became the mirror'
        Assert-Rig ((Find-Named $follower 'Clash B').Count -eq 1) 'there is one Clash B'

        Assert-Rig ((Select-ListItem $follower $decisions $idClashList 0) -and (Push-WindowButton $follower $decisions $idSkip)) 'Clash C: do not mirror it here'
        Assert-Rig (Wait-RigUntil { (Get-ListCount $follower $decisions $idClashList) -eq 0 -and (Get-ListCount $follower $decisions $idSkippedList) -eq 1 } 10) 'no clash left; Clash C is on the not-mirrored list'
        $mine = Find-Named $follower 'Clash C'
        Assert-Rig ($mine.Count -eq 1 -and -not $mine[0].Mirror -and $mine[0].Entries.Count -eq 1) 'my Clash C is untouched'
        $status = Get-FollowerStatus $follower
        Assert-Rig ($status -notlike '*Waiting for your decision*') "nothing is waiting any more: '$status'"

        Assert-Rig ((Select-ListItem $follower $decisions $idSkippedList 0) -and (Push-WindowButton $follower $decisions $idAgain)) 'Mirror again for Clash C'
        Assert-Rig (Wait-RigUntil { (Get-ListCount $follower $decisions $idClashList) -eq 1 } 15) 'it is a clash again, because mine still differs'
        Assert-Rig ((Select-ListItem $follower $decisions $idClashList 0) -and (Push-WindowButton $follower $decisions $idReplace)) 'Clash C: replace mine'
        Assert-Rig (Wait-Synced $main $follower 20) 'every playlist of the leader is mirrored now'

        $rock = Find-Index $follower 'Rock'
        [void](Invoke-Driver $follower 'activate' @("$rock"))
        [void](Invoke-Driver $follower 'additems' @("$rock", 'end', "0`tfile://D:\Music\Follower\added here.flac"))
        Assert-Rig (Wait-RigUntil { (Find-Named $follower 'Rock (local)').Count -eq 1 } 15) 'an edit to a mirror is kept as "Rock (local)"'
        $copy = Find-Named $follower 'Rock (local)'
        if ($copy.Count -eq 1) { Assert-Rig ($copy[0].Entries.Count -eq 4 -and -not $copy[0].Mirror -and $copy[0].Flags -match 'a') "the copy holds my four tracks and is the playlist now shown (flags '$($copy[0].Flags)')" }
        Assert-Rig (Wait-Synced $main $follower 20) 'and the mirror Rock is back to the leader''s three tracks'
        $rock = Find-Index $follower 'Rock'
        [void](Invoke-Driver $follower 'removeitems' @("$rock", '0', '1'))
        Assert-Rig (Wait-RigUntil { @((Get-Lists $follower) | Where-Object { $_.Name.StartsWith('Rock (local') }).Count -eq 2 } 15) 'a second edit makes a second local copy'
        $second = @((Get-Lists $follower) | Where-Object { $_.Name -ceq 'Rock (local 2)' })
        Assert-Rig ($second.Count -eq 1 -and $second[0].Flags -notmatch 'a') 'a copy of a mirror that was not being shown does not take over the view'
        Assert-Rig (Wait-Synced $main $follower 20) 'the mirror is put back again'
        $copies = @((Get-Lists $follower) | Where-Object { $_.Name.StartsWith('Rock (local') } | ForEach-Object { $_.Name })
        Note ("{0}: local copies are named {1}" -f $definition.name, ($copies -join ', '))

        $jazz = Find-Index $follower 'Jazz'
        [void](Invoke-Driver $follower 'rename' @("$jazz", 'My Jazz'))
        Assert-Rig (Wait-RigUntil { (Find-Index $follower 'My Jazz' $false) -ge 0 -and (Find-Index $follower 'Jazz' $true) -ge 0 } 15) 'a renamed mirror: my name goes to a copy and the mirror is called Jazz again'
        Assert-Rig (Wait-Synced $main $follower 20) 'mirrors equal the leader after the rename'

        $keep = Find-Index $follower 'Keep 01'
        $before = (Get-Lists $follower).Count
        [void](Invoke-Driver $follower 'undobackup' @("$keep"))
        [void](Invoke-Driver $follower 'removeitems' @("$keep", '0', '1'))
        [void](Invoke-Driver $follower 'undo' @("$keep"))
        Start-Sleep -Seconds 5
        Assert-Rig ((Get-Lists $follower).Count -eq $before) 'an edit undone within a second and a half leaves no copy'

        [void](Invoke-Driver $follower 'remove' @("$(Find-Index $follower 'Keep 02')"))
        [void](Invoke-Driver $main 'additems' @("$(Find-Index $main 'Keep 02' $false)", 'end', "0`tfile://D:\Music\Keep 2\later.flac"))
        Start-Sleep -Seconds 7
        Assert-Rig ((Find-Named $follower 'Keep 02').Count -eq 0) 'a mirror deleted on the follower stays gone when the leader changes it'
        Assert-Rig (Wait-RigUntil { (Get-ListCount $follower $decisions $idSkippedList) -eq 1 } 10) 'it is on the not-mirrored list'
        Assert-Rig ((Select-ListItem $follower $decisions $idSkippedList 0) -and (Push-WindowButton $follower $decisions $idAgain)) 'Mirror again for Keep 02'
        Assert-Rig (Wait-Synced $main $follower 20) 'it comes back with the leader''s current tracks'

        Assert-Rig (Open-UnisonPage $follower) 'the follower page opens'
        Assert-Rig (([RigWindows]::SetChecked([uint32]$follower.Process.Id, 'Preferences', $idReturn, $true)) -and (Push-RigApply $follower)) 'deleted mirrors come back: switched on'
        [void](Close-UnisonPage $follower)
        Assert-Rig (Wait-Synced $main $follower 30) 'still in step after the setting changed'
        [void](Invoke-Driver $follower 'remove' @("$(Find-Index $follower 'Keep 03')"))
        Assert-Rig (Wait-RigUntil { (Find-Named $follower 'Keep 03').Count -eq 1 } 30) 'with that setting a deleted mirror comes back by itself'
        Assert-Rig (Wait-Synced $main $follower 20) 'and holds the leader''s tracks'

        foreach ($n in 1..4) { [void](Invoke-Driver $main 'remove' @("$(Find-Index $main "Few $n" $false)")) }
        Assert-Rig (Wait-Synced $main $follower 30) 'four playlists deleted on the leader are deleted on the follower without a question'

        foreach ($n in 1..6) { [void](Invoke-Driver $main 'remove' @("$(Find-Index $main "Del $n" $false)")) }
        Start-Sleep -Seconds 9
        $held = @((Get-Lists $follower) | Where-Object { $_.Name -like 'Del ?' -and $_.Mirror })
        Assert-Rig ($held.Count -eq 6) "six deletions at once are held back ($($held.Count) of 6 still there)"
        if (-not (Wait-RigUntil { (Get-ListCount $follower $decisions $idClashList) -ge 0 } 1)) { Open-Decisions $follower }
        $question = ''
        Assert-Rig (Wait-RigUntil { $script:question = Get-WindowText $follower $decisions $idDeleteText; $script:question -like 'The leader removed 6 playlists:*Delete them here too?' } 10) "the window asks: '$(Get-WindowText $follower $decisions $idDeleteText)'"
        Save-RigWindowShot $follower $decisions (Join-Path $Out "$($definition.name)-decisions-deletions.png")
        Assert-Rig (Push-WindowButton $follower $decisions $idDeleteNo) 'Keep them pressed'
        Assert-Rig (Wait-RigUntil { @((Get-Lists $follower) | Where-Object { $_.Name -like 'Del ?' -and -not $_.Mirror }).Count -eq 6 } 15) 'the six stay, as ordinary playlists'
        Assert-Rig (Wait-Synced $main $follower 20) 'the mirrors equal the leader'

        foreach ($n in 1..6) { [void](Add-Playlist $main "Gone $n" (Tracks "Gone $n" 2)) }
        Assert-Rig (Wait-Synced $main $follower 30) 'six new playlists arrive'
        foreach ($n in 1..6) { [void](Invoke-Driver $main 'remove' @("$(Find-Index $main "Gone $n" $false)")) }
        Assert-Rig (Wait-RigUntil { (Get-WindowText $follower $decisions $idDeleteText) -like 'The leader removed 6 playlists:*' } 20) 'the window asks about six deletions again'
        Assert-Rig (Push-WindowButton $follower $decisions $idDeleteYes) 'Delete them pressed'
        Assert-Rig (Wait-RigUntil { @((Get-Lists $follower) | Where-Object { $_.Name -like 'Gone ?' }).Count -eq 0 } 15) 'the six are deleted'
        Assert-Rig (Wait-Synced $main $follower 20) 'the mirrors equal the leader'
        $mine = Find-Named $follower 'Mine'
        Assert-Rig ($mine.Count -eq 1 -and $mine[0].Entries.Count -eq 2 -and -not $mine[0].Mirror) 'the follower''s own playlist was never touched'

        Assert-Rig (Close-Decisions $follower) 'the decisions window closes'
        foreach ($rig in @($follower, $main)) {
            $stopped = Stop-Rig $rig
            Assert-Rig ($stopped.Clean -and $stopped.Milliseconds -lt 5000) "$($rig.Name) closes cleanly ($($stopped.Milliseconds) ms, exit code $($stopped.ExitCode))"
            Assert-Rig ((Get-RigCrashReports $rig).Count -eq 0) "$($rig.Name): no crash report"
        }
    } finally {
        Stop-RigHard $main
        Stop-RigHard $follower
    }
}

try {
    $old = @{ installer = 'foobar2000_v1.6.20.exe'; platform = 'Win32' }
    $new64 = @{ installer = 'foobar2000-x64_v2.26.3.exe'; platform = 'x64' }
    $new32 = @{ installer = 'foobar2000_v2.26.3.exe'; platform = 'Win32' }
    $definitions = @(
        @{ name = '1.6.20'; main = $old; follower = $old },
        @{ name = '2.26.3-x64'; main = $new64; follower = $new64 },
        @{ name = '1.6.20-main-2.26.3-x86-follower'; main = $old; follower = $new32 }
    )
    $port = 47951
    foreach ($definition in $definitions) {
        if ($Only -and $definition.name -notlike "*$Only*") { continue }
        try {
            Test-Pair $definition $port
        } catch {
            Assert-Rig $false "$($definition.name) stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
            Save-RigScreenshot (Join-Path $Out "decide-$($definition.name)-stopped.png")
            Get-Process foobar2000 -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith((Join-Path $root 'rigs')) } | Stop-Process -Force
        }
        $port += 10
    }
} catch {
    Assert-Rig $false "scenario stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
} finally {
    Complete-RigRun $Out
}

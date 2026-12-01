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
$idName = 1102
$idStatus = 1106
$idMain = 1109
$idSearch = 1110
$idDecisions = 1116
$idClashList = 1201
$idKeep = 1202
$idDeleteText = 1205
$idDeleteYes = 1206
$idSkippedList = 1208
$idAgain = 1209
$decisions = 'Unison: playlists waiting'
$mirrorProperty = '9B526E5C-C5B7-4FE6-B2E7-C4DDFC882998'
$cache = Join-Path $root 'cache'
$bin = Join-Path $root 'build\bin'
$package = Join-Path $root 'build\package\foo_unison.fb2k-component'
$script:shot = 0

function Note($text) { Write-Rig "note: $text" }

function Wait-Until {
    param([scriptblock]$Condition, [double]$TimeoutSeconds = 15)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while ($watch.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        if (& $Condition) { return $true }
        Start-Sleep -Milliseconds 100
    }
    return $false
}

function Shoot($rig, [string]$title, [string]$what) {
    $script:shot++
    $file = Join-Path $Out ('{0:D2}-{1}.png' -f $script:shot, $what)
    Save-RigWindowShot $rig $title $file
    Note ("picture {0:D2}: {1}" -f $script:shot, $what)
}

function Shoot-Main($rig, [string]$what) {
    Shoot $rig 'foobar2000 v' $what
}

function Get-Console($rig, [string]$label) {
    $lines = @((Invoke-Driver $rig 'console' @('clear')) | Where-Object { $_ -like "L`t*" } | ForEach-Object { ($_ -split "`t", 2)[1] })
    foreach ($line in $lines) { Write-Rig "  console $($rig.Name) [$label]: $line" }
}

function Get-Names($rig) {
    $names = New-Object System.Collections.Generic.List[string]
    $current = $null
    foreach ($line in (Invoke-Driver $rig 'list' @($mirrorProperty))) {
        if ($line.StartsWith("P`t")) { $current = ($line -split "`t")[2]; $names.Add($current) }
        elseif ($line.StartsWith("X`t") -and $current) { $names[$names.Count - 1] = "$current (mirror)" }
    }
    return ,$names.ToArray()
}

function Get-Lists($rig) {
    $lists = New-Object System.Collections.Generic.List[object]
    $current = $null
    $lines = Invoke-Driver $rig 'dump' @($mirrorProperty)
    foreach ($line in $lines) {
        if ($line.StartsWith("P`t")) {
            $parts = $line -split "`t"
            $current = [pscustomobject]@{ Name = $parts[2]; Mirror = $false; Paths = New-Object System.Collections.Generic.List[string] }
            $lists.Add($current)
        } elseif ($line.StartsWith("X`t") -and $current) {
            $current.Mirror = $true
        } elseif ($line.StartsWith("E`t") -and $current) {
            $current.Paths.Add((($line -split "`t", 3)[2] -replace '\\\\', '\'))
        }
    }
    return ,$lists.ToArray()
}

function Get-Tracks($rig, [string]$name, [bool]$mirror, [switch]$Sorted) {
    $found = @((Get-Lists $rig) | Where-Object { $_.Name -ceq $name -and $_.Mirror -eq $mirror })
    if ($found.Count -ne 1) { return "$($found.Count) playlists" }
    $tracks = [string[]]@($found[0].Paths | ForEach-Object { [IO.Path]::GetFileNameWithoutExtension($_) })
    if ($Sorted) { [Array]::Sort($tracks, [StringComparer]::Ordinal) }
    return ($tracks -join ',')
}

function Find-Index($rig, [string]$name) {
    foreach ($line in (Invoke-Driver $rig 'list')) {
        $parts = $line -split "`t"
        if ($parts[0] -eq 'P' -and $parts[2] -ceq $name) { return [int]$parts[1] }
    }
    return -1
}

function Add-Playlist($rig, [string]$name, [string[]]$paths) {
    $index = (Invoke-Driver $rig 'create' @($name))[0]
    if ($paths.Count -gt 0) { [void](Invoke-Driver $rig 'additems' (@($index, 'end') + ($paths | ForEach-Object { "0`t$_" }))) }
    return $index
}

function Install-From-Package($definition, [string]$name) {
    $rig = New-Rig -Root (Join-Path $root 'rigs') -Name $name -Installer (Join-Path $cache $definition.installer) -Platform $definition.platform
    Add-RigComponent $rig (Join-Path $bin "$($definition.platform)\foo_unison_testdriver.dll")
    Assert-Rig ((Start-Rig $rig) -ge 0) "$name started"
    Assert-Rig (Close-RigFirstRunDialog $rig) "${name}: closed the first-run appearance dialog"
    $firstId = $rig.Process.Id
    $watch = [Diagnostics.Stopwatch]::StartNew()
    Start-Process $rig.Exe -ArgumentList '/addcomponent', "`"$package`"" -WorkingDirectory $rig.Dir
    Assert-Rig (Wait-Until { (Get-RigDialogTitles $rig) -contains 'foobar2000 Component Installer' }) "${name}: foobar2000 asks whether to install"
    Shoot $rig 'foobar2000 Component Installer' "$name-install-question"
    Assert-Rig (Invoke-RigButton $rig 'foobar2000 Component Installer' 'Yes') "${name}: Yes"
    Assert-Rig (Wait-Until { Invoke-RigButton $rig 'Preferences: Components' 'Apply' }) "${name}: Apply on the Components page"
    Start-Sleep -Milliseconds 300
    $prompted = Wait-Until { @((Get-RigDialogTitles $rig) | Where-Object { $_ -ne 'Preferences: Components' }).Count -gt 0 } 10
    if ($prompted) {
        $title = @((Get-RigDialogTitles $rig) | Where-Object { $_ -ne 'Preferences: Components' })[0]
        Assert-Rig ((Invoke-RigButton $rig $title 'OK') -or (Invoke-RigButton $rig $title 'Yes')) "${name}: restart prompt '$title' confirmed"
    } else {
        Note "${name}: no prompt followed Apply within 10 s (allowed: foobar2000 may restart without asking; the restart is checked next)"
    }
    $ready = Join-Path $rig.Driver 'ready'
    $restarted = Wait-Until {
        if (-not (Test-Path $ready)) { return $false }
        $text = ''
        try { $text = [IO.File]::ReadAllText($ready).Trim() } catch { return $false }
        return ($text -ne '' -and $text -ne "$firstId")
    } 40
    Assert-Rig $restarted "${name}: installed and restarted in $([math]::Round($watch.Elapsed.TotalSeconds, 1)) s"
    $rig.Process = Get-Process -Id ([int][IO.File]::ReadAllText($ready).Trim())
    $null = $rig.Process.Handle
    Start-Sleep -Seconds 1
    return $rig
}

$main = $null
$follower = $null
try {
    $main = Install-From-Package @{ installer = 'foobar2000_v1.6.20.exe'; platform = 'Win32' } 'walk-main-1.6.20'
    $follower = Install-From-Package @{ installer = 'foobar2000-x64_v2.26.3.exe'; platform = 'x64' } 'walk-follower-2.26.3-x64'

    [void](Add-Playlist $main 'Evening' @('file://D:\Music\Evening\01.flac', 'file://D:\Music\Evening\02.flac', 'file://D:\Music\Evening\03.flac'))
    [void](Add-Playlist $main 'Workout' @('file://D:\Music\Workout\01.flac', 'file://D:\Music\Workout\02.flac'))
    [void](Add-Playlist $main 'Party' @('file://D:\Music\Party\01.flac'))
    [void](Add-Playlist $follower 'My own' @('file://D:\Music\Mine\01.flac'))
    [void](Add-Playlist $follower 'Party' @('file://D:\Music\Elsewhere\party.flac', 'file://D:\Music\Elsewhere\party 2.flac'))

    Assert-Rig (Open-UnisonPage $main) 'main: the page opens'
    Shoot $main 'Preferences' 'main-page-first-look'
    Assert-Rig ((Set-PageChoice $main $idRole 1) -and (Set-PageText $main $idName 'Living room')) 'main: Leader chosen, named Living room'
    Shoot $main 'Preferences' 'main-page-main-chosen'
    Assert-Rig (Push-RigApply $main) 'main: Apply'
    Assert-Rig (Wait-Until { (Get-PageText $main $idStatus) -like 'Listening on port *' } 20) "main: '$(Get-PageText $main $idStatus)'"
    Shoot $main 'Preferences' 'main-page-listening'
    Assert-Rig (Close-UnisonPage $main) 'main: the page closes'
    Get-Console $main 'main role on'

    Assert-Rig (Open-UnisonPage $follower) 'follower: the page opens'
    Shoot $follower 'Preferences' 'follower-page-first-look'
    Assert-Rig (Set-PageChoice $follower $idRole 2) 'follower: Follower chosen'
    $listed = Wait-Until { (Get-PageChoiceCount $follower $idMain) -ge 2 } 8
    Assert-Rig $listed "follower: the search lists the leader by itself ($(Get-PageChoiceCount $follower $idMain) entries)"
    Shoot $follower 'Preferences' 'follower-page-after-search'
    Assert-Rig (Set-PageChoice $follower $idMain 1) 'follower: Living room picked'
    Shoot $follower 'Preferences' 'follower-page-main-picked'
    Assert-Rig (Push-RigApply $follower) 'follower: Apply'
    $connected = Wait-Until { (Get-PageText $follower $idStatus) -like 'Connected to "Living room"*' } 20
    Assert-Rig $connected "follower: '$(Get-PageText $follower $idStatus)'"
    Start-Sleep -Seconds 3
    Shoot $follower 'Preferences' 'follower-page-connected'
    Assert-Rig (Close-UnisonPage $follower) 'follower: the page closes'
    Shoot-Main $follower 'follower-playlists-after-first-sync'
    Note "follower playlists: $((Get-Names $follower) -join ' | ')"
    Get-Console $follower 'first sync'

    Assert-Rig (Open-UnisonPage $follower) 'follower: the page opens'
    Assert-Rig (Push-PageButton $follower $idDecisions) 'follower: Decisions'
    Assert-Rig (Wait-Until { (Get-ListCount $follower $decisions $idClashList) -ge 0 } 10) 'follower: the decisions window opened'
    Shoot $follower $decisions 'follower-decisions-clash'
    Assert-Rig (Close-UnisonPage $follower) 'follower: the page closes'
    Assert-Rig ((Select-ListItem $follower $decisions $idClashList 0) -and (Push-WindowButton $follower $decisions $idKeep)) 'follower: Party, keep mine as a local copy'
    $partyKept = Wait-Until { (Get-Tracks $follower 'Party' $true) -ceq '01' -and (Get-Tracks $follower 'Party (local)' $false) -ceq 'party,party 2' } 15
    Assert-Rig $partyKept "follower: the leader's Party is mirrored with its one track, and mine is kept as Party (local) with my two tracks (mirror '$(Get-Tracks $follower 'Party' $true)', mine '$(Get-Tracks $follower 'Party (local)' $false)')"
    Shoot $follower $decisions 'follower-decisions-after-keep'
    Note "follower playlists: $((Get-Names $follower) -join ' | ')"

    $evening = Find-Index $main 'Evening'
    [void](Invoke-Driver $main 'additems' @("$evening", 'end', "0`tfile://D:\Music\Evening\04.flac"))
    [void](Invoke-Driver $main 'rename' @("$(Find-Index $main 'Workout')", 'Morning run'))
    [void](Add-Playlist $main 'New this week' @('file://D:\Music\New\01.flac'))
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $arrived = Wait-Until { (Get-Tracks $follower 'Evening' $true) -ceq '01,02,03,04' -and (Get-Tracks $follower 'Morning run' $true) -ceq '01,02' -and (Get-Tracks $follower 'New this week' $true) -ceq '01' -and (Get-Tracks $follower 'Workout' $true) -ceq '0 playlists' } 20
    Assert-Rig $arrived "follower: an append, a rename and a new playlist arrived in $([math]::Round($watch.Elapsed.TotalSeconds, 1)) s (Evening '$(Get-Tracks $follower 'Evening' $true)', Morning run '$(Get-Tracks $follower 'Morning run' $true)', New this week '$(Get-Tracks $follower 'New this week' $true)', Workout mirrors left: $(Get-Tracks $follower 'Workout' $true))"
    Shoot-Main $follower 'follower-playlists-after-main-edits'
    Get-Console $follower 'main edits'

    $mirror = Find-Index $follower 'Evening'
    [void](Invoke-Driver $follower 'activate' @("$mirror"))
    $before = Get-Tracks $follower 'Evening' $true
    [void](Invoke-Driver $follower 'removeitems' @("$mirror", '0', '1'))
    [void](Invoke-Driver $follower 'moveitem' @("$mirror", '0', '2'))
    Start-Sleep -Seconds 4
    $names = Get-Names $follower
    Assert-Rig (($names -contains 'Evening (mirror)') -and -not ($names -contains 'Evening (local)')) 'follower: a track removed from the Evening mirror and another moved keep it a mirror, with no local copy'
    $after = Get-Tracks $follower 'Evening' $true
    Assert-Rig ($after -ceq '03,04,02') "follower: the Evening mirror holds my edit, 01 removed and 02 moved to the end ('$before' became '$after')"
    [void](Invoke-Driver $main 'additems' @("$evening", 'end', "0`tfile://D:\Music\Evening\05.flac"))
    $grew = Wait-Until { (Get-Tracks $follower 'Evening' $true -Sorted) -ceq '02,03,04,05' } 15
    Assert-Rig $grew "follower: the leader's next Evening track arrived and the removed one stayed out (Evening '$(Get-Tracks $follower 'Evening' $true)')"
    Shoot-Main $follower 'follower-after-editing-a-mirror'
    [void](Invoke-Driver $follower 'rename' @("$(Find-Index $follower 'Evening')", 'Evening, my way'))
    Assert-Rig (Wait-Until { $names = Get-Names $follower; ($names -contains 'Evening, my way') -and ($names -contains 'Evening (mirror)') } 10) 'follower: a renamed mirror is kept as a copy under my name and the mirror is Evening again'
    Note "follower playlists: $((Get-Names $follower) -join ' | ')"
    Get-Console $follower 'edit of a mirror'
    Assert-Rig (Open-UnisonPage $follower) 'follower: the page opens'
    Assert-Rig ([RigWindows]::ClickButton([uint32]$follower.Process.Id, 'Preferences', 'Mirror options')) 'follower: Mirror options'
    Assert-Rig (Wait-Until { [RigWindows]::FindWindow([uint32]$follower.Process.Id, 'Unison: mirror options') -ne [IntPtr]::Zero } 10) 'follower: the mirror options window opened'
    Shoot $follower 'Unison: mirror options' 'follower-mirror-options'
    [void][RigWindows]::ClickButton([uint32]$follower.Process.Id, 'Unison: mirror options', 'Cancel')
    Assert-Rig (Wait-Until { [RigWindows]::FindWindow([uint32]$follower.Process.Id, 'Unison: mirror options') -eq [IntPtr]::Zero } 10) 'follower: Cancel closed the mirror options window'
    Assert-Rig (Close-UnisonPage $follower) 'follower: the page closes'

    [void](Invoke-Driver $follower 'remove' @("$(Find-Index $follower 'New this week')"))
    Start-Sleep -Seconds 3
    Assert-Rig (-not ((Get-Names $follower) -contains 'New this week (mirror)')) 'follower: a mirror deleted here stays gone'
    Assert-Rig (Wait-Until { (Get-ListCount $follower $decisions $idSkippedList) -eq 1 } 10) 'follower: it is listed as not mirrored here'
    Shoot $follower $decisions 'follower-decisions-not-mirrored'
    Assert-Rig ((Select-ListItem $follower $decisions $idSkippedList 0) -and (Push-WindowButton $follower $decisions $idAgain)) 'follower: Mirror again'
    Assert-Rig (Wait-Until { (Get-Names $follower) -contains 'New this week (mirror)' } 15) 'follower: it came back'

    foreach ($n in 1..6) { [void](Add-Playlist $main "Temporary $n" @("file://D:\Music\Temp\$n.flac")) }
    Assert-Rig (Wait-Until { @((Get-Names $follower) | Where-Object { $_ -like 'Temporary * (mirror)' }).Count -eq 6 } 20) 'follower: six new playlists arrived'
    foreach ($n in 1..6) { [void](Invoke-Driver $main 'remove' @("$(Find-Index $main "Temporary $n")")) }
    Assert-Rig (Wait-Until { (Get-WindowText $follower $decisions $idDeleteText) -like 'The leader removed 6 playlists*' } 20) "follower: '$(Get-WindowText $follower $decisions $idDeleteText)'"
    Shoot $follower $decisions 'follower-decisions-six-deletions'
    Assert-Rig (Open-UnisonPage $follower) 'follower: the page opens'
    Shoot $follower 'Preferences' 'follower-page-decision-waiting'
    Assert-Rig (Close-UnisonPage $follower) 'follower: the page closes'
    Assert-Rig (Push-WindowButton $follower $decisions $idDeleteYes) 'follower: Delete them'
    Assert-Rig (Wait-Until { @((Get-Names $follower) | Where-Object { $_ -like 'Temporary *' }).Count -eq 0 } 15) 'follower: the six are deleted'
    [void][RigWindows]::CloseWindow([uint32]$follower.Process.Id, $decisions)
    Get-Console $follower 'deletions'

    Assert-Rig (Open-UnisonPage $main) 'main: the page opens'
    Shoot $main 'Preferences' 'main-page-with-follower'
    Assert-Rig (Close-UnisonPage $main) 'main: the page closes'
    Shoot-Main $follower 'follower-playlists-at-the-end'
    Note "main playlists: $((Get-Names $main) -join ' | ')"
    Note "follower playlists: $((Get-Names $follower) -join ' | ')"

    foreach ($rig in @($follower, $main)) {
        $stopped = Stop-Rig $rig
        Assert-Rig $stopped.Clean "$($rig.Name) closes cleanly ($($stopped.Milliseconds) ms, exit code $($stopped.ExitCode))"
        Assert-Rig ((Get-RigCrashReports $rig).Count -eq 0) "$($rig.Name): no crash report"
    }
} catch {
    Assert-Rig $false "walk stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'walk-stopped.png')
} finally {
    if ($main) { Stop-RigHard $main }
    if ($follower) { Stop-RigHard $follower }
    Complete-RigRun $Out
}

#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$port = $productPort
$shots = 0

function Shoot($rig, [string]$title, [string]$what) {
    $script:shots++
    Save-RigWindowShot $rig $title (Join-Path $Out ('{0:D2}-{1}.png' -f $script:shots, $what))
    Note ("picture {0:D2}: {1}" -f $script:shots, $what)
}

function Shoot-Main($rig, [string]$what) {
    Shoot $rig 'foobar2000 v' $what
}

function Show-Console($rig, [string]$label) {
    foreach ($line in (Get-ConsoleLines $rig -Clear)) { Write-Rig "  console $($rig.Name) [$label]: $line" }
}

function Show-Names($rig, [string]$who) {
    Note "$who playlists: $(@((Get-Heads $rig) | ForEach-Object { "$($_.Name)$(if ($_.Mirror) { ' (mirror)' })" }) -join ' | ')"
}

function Get-Tracks($rig, [string]$name, [string]$kind, [switch]$Sorted) {
    $found = Find-Lists $rig $name $kind
    if ($found.Count -ne 1) { return "$($found.Count) playlists" }
    $tracks = [string[]]@($found[0].Paths | ForEach-Object { [IO.Path]::GetFileNameWithoutExtension($_) })
    if ($Sorted) { [Array]::Sort($tracks, [StringComparer]::Ordinal) }
    return ($tracks -join ',')
}

function New-FromPackage([string]$name, [string]$build) {
    $rig = New-Instance $name $build -Plain
    if (-not (Install-UnisonPackage $rig $name)) { throw "$name did not come back after installing the package" }
    return $rig
}

try {
    $main = New-FromPackage 'walk-main-1.6.20' '1.6.20'
    $follower = New-FromPackage 'walk-follower-2.26.3-x64' '2.26.3-x64'

    [void](Add-Playlist $main 'Evening' @('file://D:\Music\Evening\01.flac', 'file://D:\Music\Evening\02.flac', 'file://D:\Music\Evening\03.flac'))
    [void](Add-Playlist $main 'Workout' @('file://D:\Music\Workout\01.flac', 'file://D:\Music\Workout\02.flac'))
    [void](Add-Playlist $main 'Party' @('file://D:\Music\Party\01.flac'))
    [void](Add-Playlist $follower 'My own' @('file://D:\Music\Mine\01.flac'))
    [void](Add-Playlist $follower 'Party' @('file://D:\Music\Elsewhere\party.flac', 'file://D:\Music\Elsewhere\party 2.flac'))

    Assert-Rig (Open-UnisonPage $main) 'main: the page opens'
    Shoot $main $titlePage 'main-page-first-look'
    Assert-Rig ((Set-PageChoice $main $idRole $roleLeader) -and (Set-PageText $main $idName 'Living room')) 'main: Leader chosen, named Living room'
    Shoot $main $titlePage 'main-page-main-chosen'
    Assert-Rig (Push-RigApply $main) 'main: Apply'
    Assert-Rig (Wait-Status $main ($say.Listening -f $port) 20) "main: '$(Get-Status $main)'"
    Add-KnownLeader $port 'Living room'
    Shoot $main $titlePage 'main-page-listening'
    Assert-Rig (Close-UnisonPage $main) 'main: the page closes'
    Show-Console $main 'main role on'

    Assert-Rig (Open-UnisonPage $follower) 'follower: the page opens'
    Shoot $follower $titlePage 'follower-page-first-look'
    Assert-Rig (Set-PageChoice $follower $idRole $roleFollower) 'follower: Follower chosen'
    $picked = Wait-RigUntil { (Get-PageChoice $follower $idMain) -ge 1 } 8
    Assert-Rig $picked "follower: the search lists the leader by itself and picks it, as it is the only one ($((Get-PageChoices $follower $idMain) -join ' | '))"
    Shoot $follower $titlePage 'follower-page-after-search'
    $label = Select-RigLeader $follower 'Living room'
    Assert-Rig ($label -like 'Living room at *') "follower: Living room picked ('$label')"
    Shoot $follower $titlePage 'follower-page-main-picked'
    Assert-Rig (Push-RigApply $follower) 'follower: Apply'
    Assert-Follows $follower "127.0.0.1:$port" 20
    Start-Sleep -Seconds 3
    Shoot $follower $titlePage 'follower-page-connected'
    Assert-Rig (Close-UnisonPage $follower) 'follower: the page closes'
    Shoot-Main $follower 'follower-playlists-after-first-sync'
    Show-Names $follower 'follower'
    Show-Console $follower 'first sync'

    Open-Decisions $follower
    Shoot $follower $titleDecisions 'follower-decisions-clash'
    Assert-Rig (Push-Answer $follower $idClashList 0 $idKeep) 'follower: Party, keep mine as a local copy'
    $partyKept = Wait-RigUntil { (Get-Tracks $follower 'Party' 'mirror') -ceq '01' -and (Get-Tracks $follower 'Party (local)' 'own') -ceq 'party,party 2' } 15
    Assert-Rig $partyKept "follower: the leader's Party is mirrored with its one track, and mine is kept as Party (local) with my two tracks (mirror '$(Get-Tracks $follower 'Party' 'mirror')', mine '$(Get-Tracks $follower 'Party (local)' 'own')')"
    Shoot $follower $titleDecisions 'follower-decisions-after-keep'
    Show-Names $follower 'follower'

    $evening = Find-Index $main 'Evening'
    Add-Items $main $evening @('file://D:\Music\Evening\04.flac')
    [void](Invoke-Driver $main 'rename' @("$(Find-Index $main 'Workout')", 'Morning run'))
    [void](Add-Playlist $main 'New this week' @('file://D:\Music\New\01.flac'))
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $arrived = Wait-RigUntil { (Get-Tracks $follower 'Evening' 'mirror') -ceq '01,02,03,04' -and (Get-Tracks $follower 'Morning run' 'mirror') -ceq '01,02' -and (Get-Tracks $follower 'New this week' 'mirror') -ceq '01' -and (Get-Tracks $follower 'Workout' 'mirror') -ceq '0 playlists' } 20
    Assert-Rig $arrived "follower: an append, a rename and a new playlist arrived in $([math]::Round($watch.Elapsed.TotalSeconds, 1)) s (Evening '$(Get-Tracks $follower 'Evening' 'mirror')', Morning run '$(Get-Tracks $follower 'Morning run' 'mirror')', New this week '$(Get-Tracks $follower 'New this week' 'mirror')', Workout mirrors left: $(Get-Tracks $follower 'Workout' 'mirror'))"
    Shoot-Main $follower 'follower-playlists-after-main-edits'
    Show-Console $follower 'main edits'

    $mirror = Find-Index $follower 'Evening'
    [void](Invoke-Driver $follower 'activate' @("$mirror"))
    $before = Get-Tracks $follower 'Evening' 'mirror'
    [void](Invoke-Driver $follower 'removeitems' @("$mirror", '0', '1'))
    [void](Invoke-Driver $follower 'moveitem' @("$mirror", '0', '2'))
    Start-Sleep -Seconds 4
    Assert-Rig ((Test-List $follower 'Evening' 'mirror') -and -not (Test-List $follower 'Evening (local)')) 'follower: a track removed from the Evening mirror and another moved keep it a mirror, with no local copy'
    $after = Get-Tracks $follower 'Evening' 'mirror'
    Assert-Rig ($after -ceq '03,04,02') "follower: the Evening mirror holds my edit, 01 removed and 02 moved to the end ('$before' became '$after')"
    Add-Items $main $evening @('file://D:\Music\Evening\05.flac')
    $grew = Wait-RigUntil { (Get-Tracks $follower 'Evening' 'mirror' -Sorted) -ceq '02,03,04,05' } 15
    Assert-Rig $grew "follower: the leader's next Evening track arrived and the removed one stayed out (Evening '$(Get-Tracks $follower 'Evening' 'mirror')')"
    Shoot-Main $follower 'follower-after-editing-a-mirror'
    [void](Invoke-Driver $follower 'rename' @("$(Find-Index $follower 'Evening')", 'Evening, my way'))
    Assert-Rig (Wait-RigUntil { (Test-List $follower 'Evening, my way' 'own') -and (Test-List $follower 'Evening' 'mirror') } 10) 'follower: a renamed mirror is kept as a copy under my name and the mirror is Evening again'
    Show-Names $follower 'follower'
    Show-Console $follower 'edit of a mirror'
    Assert-Rig (Open-UnisonPage $follower) 'follower: the page opens'
    Assert-Rig (Open-Options $follower) 'follower: Mirror options opens its window'
    Shoot $follower $titleOptions 'follower-mirror-options'
    Assert-Rig (Close-Options $follower 'Cancel') 'follower: Cancel closed the mirror options window'
    Assert-Rig (Close-UnisonPage $follower) 'follower: the page closes'

    [void](Invoke-Driver $follower 'remove' @("$(Find-Index $follower 'New this week')"))
    Start-Sleep -Seconds 3
    Assert-Rig (-not (Test-List $follower 'New this week')) 'follower: a mirror deleted here stays gone'
    Assert-Rig (Wait-RigUntil { (Get-Skipped $follower) -eq 1 -and (Get-SkippedNames $follower) -ccontains 'New this week' } 10) 'follower: it is listed as not mirrored here'
    Shoot $follower $titleDecisions 'follower-decisions-not-mirrored'
    Assert-Rig (Push-Answer $follower $idSkippedList 0 $idAgain) 'follower: Mirror again'
    Assert-Rig (Wait-RigUntil { Test-List $follower 'New this week' 'mirror' } 15) 'follower: it came back'

    foreach ($n in 1..6) { [void](Add-Playlist $main "Temporary $n" @("file://D:\Music\Temp\$n.flac")) }
    Assert-Rig (Wait-RigUntil { @((Get-Heads $follower) | Where-Object { $_.Name -like 'Temporary *' -and $_.Mirror }).Count -eq 6 } 20) 'follower: six new playlists arrived'
    foreach ($n in 1..6) { [void](Invoke-Driver $main 'remove' @("$(Find-Index $main "Temporary $n")")) }
    Assert-Rig (Wait-RigUntil { (Get-DeleteQuestion $follower) -like ($say.AskDeleteMany -f 6) } 20) "follower: '$(Get-DeleteQuestion $follower)'"
    Shoot $follower $titleDecisions 'follower-decisions-six-deletions'
    Assert-Rig (Open-UnisonPage $follower) 'follower: the page opens'
    Shoot $follower $titlePage 'follower-page-decision-waiting'
    Assert-Rig (Close-UnisonPage $follower) 'follower: the page closes'
    Assert-Rig (Push-WindowButton $follower $titleDecisions $idDeleteYes) 'follower: Delete them'
    Assert-Rig (Wait-RigUntil { @((Get-Heads $follower) | Where-Object { $_.Name -like 'Temporary *' }).Count -eq 0 } 15) 'follower: the six are deleted'
    Assert-Rig (Close-Decisions $follower) 'follower: the decisions window closes'
    Show-Console $follower 'deletions'

    Assert-Rig (Open-UnisonPage $main) 'main: the page opens'
    Shoot $main $titlePage 'main-page-with-follower'
    Assert-Rig (Close-UnisonPage $main) 'main: the page closes'
    Shoot-Main $follower 'follower-playlists-at-the-end'
    Show-Names $main 'main'
    Show-Names $follower 'follower'

    Close-Rigs @($follower, $main)
} catch {
    Assert-Rig $false "walk stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'walk-stopped.png')
} finally {
    Complete-RigRun $Out
}

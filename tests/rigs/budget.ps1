#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [string]$Only = ''
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$slowest = 100

function Get-Sorted($list) {
    $sorted = [string[]]@($list.Entries)
    [Array]::Sort($sorted, [StringComparer]::Ordinal)
    return [pscustomobject]@{ Name = $list.Name; Mirror = $list.Mirror; Entries = $sorted; Paths = $sorted }
}

function Get-Expected($list) {
    if ($script:keptOut.ContainsKey($list.Name)) {
        $gone = $script:keptOut[$list.Name]
        $left = @($list.Entries | Where-Object { $_ -cne $gone })
        return [pscustomobject]@{ Name = $list.Name; Mirror = $list.Mirror; Entries = $left; Paths = $left }
    }
    if ($script:ownOrder -ccontains $list.Name) { return (Get-Sorted $list) }
    return $list
}

function Get-FollowerDifference($main, $follower) {
    $shared = @((Get-Lists $main) | ForEach-Object { Get-Expected $_ })
    $lists = @((Get-Lists $follower) | ForEach-Object { if ($_.Mirror -and $script:ownOrder -ccontains $_.Name) { Get-Sorted $_ } else { $_ } })
    return (Get-RigFollowerDifference -Shared $shared -Own $follower.Own -Lists $lists -OwnMayBeAdopted)
}

function Assert-Steps($rig, [string]$label) {
    $steps = @((Get-ConsoleLines $rig -Clear) | Where-Object { $_ -match $say.LogStep } | ForEach-Object { [pscustomobject]@{ Ms = [int]([regex]::Match($_, $say.LogStep).Groups['ms'].Value); Line = $_ -replace '^.*Unison: ', '' } } | Sort-Object Ms -Descending)
    $longest = if ($steps.Count) { $steps[0].Ms } else { 0 }
    $steps | Select-Object -First 4 | ForEach-Object { Note "    $($_.Line)" }
    Assert-Rig ($longest -lt $slowest) "${label}: no step of $slowest ms or more on $($rig.Name) ($($steps.Count) steps of 15 ms or more, the longest $longest ms)"
}

function Measure-Edit($main, $follower, [string]$label, [scriptblock]$edit, [int]$waitSeconds) {
    [void](Get-ConsoleLines $main -Clear)
    [void](Get-ConsoleLines $follower -Clear)
    [void](Invoke-Driver $follower 'stall' @('start'))
    [void](Invoke-Driver $main 'stall' @('start'))
    & $edit
    Start-Sleep -Seconds $waitSeconds
    $followerPause = ((Invoke-Driver $follower 'stall' @('stop'))[0] -split "`t")[1]
    $mainPause = ((Invoke-Driver $main 'stall' @('stop'))[0] -split "`t")[1]
    Note "${label}: longest pause of the main thread $followerPause ms on the follower, $mainPause ms on the leader (which includes the edit itself)"
    Assert-Steps $follower $label
    Assert-Steps $main $label
    $difference = Get-FollowerDifference $main $follower
    Assert-Rig ($difference -eq '') "${label}: the follower's mirrors hold the leader's playlists entry for entry and in order$(if ($script:ownOrder.Count -gt 0) { " ($($script:ownOrder -join ', ') in an order of its own, compared as sets)" })$(if ($script:keptOut.Count -gt 0) { " ($(@($script:keptOut.Keys) -join ', ') without the track kept out)" }), none twice, and besides them only its own playlists$(if ($difference) { ' - ' + $difference })"
}

function New-Verbose([string]$name, [string]$build) {
    $rig = New-Instance $name $build
    Assert-Rig (Set-RigSetting $rig $verboseSetting '1') "${name}: the verbose log, which times the steps, is on"
    return $rig
}

function Test-Host([string]$build, [int]$port) {
    Write-Rig "---- $build"
    $main = New-Verbose "budget-main-$build" $build
    $follower = New-Verbose "budget-follower-$build" $build
    try {
        $script:ownOrder = @()
        $script:keptOut = @{}
        Add-Sets $main 6 20000
        Set-Leader $main $port
        Assert-Steps $main 'reading 6 playlists of 20,000 tracks when the role starts'

        $follower.Own = Get-Lists $follower
        Measure-Edit $main $follower 'first sync of 120,000 tracks' {
            Set-Follower $follower $port -Quick
        } 25
        Measure-Edit $main $follower 'one track appended to a playlist of 20,000' { Add-Items $main 1 @('file://D:\Music\appended.flac') } 8
        Measure-Edit $main $follower 'one track removed from the middle of 20,000' { [void](Invoke-Driver $main 'removeitems' @('2', '10000', '1')) } 8
        Measure-Edit $main $follower '20,000 tracks reversed' { [void](Invoke-Driver $main 'reverse' @('3') 60) } 12

        Assert-Rig (Open-UnisonPage $follower) 'the follower page opens'
        Assert-Rig ((Set-PageChecked $follower $idTags $false) -and (Push-RigApply $follower)) 'reading tags in the background switched off'
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
        Start-Sleep -Seconds 6
        Measure-Edit $main $follower '20,000 tracks reversed, tag reading off' { [void](Invoke-Driver $main 'reverse' @('4') 60) } 12

        $script:ownOrder = @('Set 05')
        Measure-Edit $main $follower 'a track moved in a mirror of 20,000 on the follower, kept' { [void](Invoke-Driver $follower 'moveitem' @("$(Find-Index $follower 'Set 05')", '19999', '0')) } 6
        Measure-Edit $main $follower 'one track appended on the leader to a mirror of 20,000 with its own order' { Add-Items $main (Find-Index $main 'Set 05') @('file://D:\Music\appended to own order.flac') } 8
        Measure-Edit $main $follower '20,000 tracks reversed on the leader, the follower keeps its own order' { [void](Invoke-Driver $main 'reverse' @("$(Find-Index $main 'Set 05')") 60) } 12
        $set04 = Find-Lists $follower 'Set 04' 'mirror'
        Assert-Rig ($set04.Count -eq 1 -and $set04[0].Entries.Count -gt 5000) "the follower has one mirror Set 04 with more than 5,000 tracks ($($set04.Count))"
        if ($set04.Count -eq 1 -and $set04[0].Entries.Count -gt 5000) { $script:keptOut['Set 04'] = $set04[0].Entries[5000] }
        Measure-Edit $main $follower 'a track removed from a mirror of 20,000 on the follower, kept' { [void](Invoke-Driver $follower 'removeitems' @("$(Find-Index $follower 'Set 04')", '5000', '1')) } 6
        Measure-Edit $main $follower 'one track appended on the leader to a mirror of 20,000 with a track kept out' { Add-Items $main (Find-Index $main 'Set 04') @('file://D:\Music\appended past a removal.flac') } 8
        Assert-NoCopies $follower 'kept changes on mirrors of 20,000: no local copy was made'
        Assert-Rig ((Get-Count $follower 'Set 05') -eq (Get-Count $main 'Set 05')) "the mirror with its own order has the leader's track count ($(Get-Count $follower 'Set 05') and $(Get-Count $main 'Set 05'))"
        Assert-Rig ((Get-Count $follower 'Set 04') -eq (Get-Count $main 'Set 04') - 1) "the mirror with a track kept out has one track fewer than the leader ($(Get-Count $follower 'Set 04') and $(Get-Count $main 'Set 04'))"

        $before = @{ main = (Get-Process -Id $main.Process.Id).TotalProcessorTime.TotalMilliseconds; follower = (Get-Process -Id $follower.Process.Id).TotalProcessorTime.TotalMilliseconds }
        [void](Get-ConsoleLines $main -Clear)
        [void](Get-ConsoleLines $follower -Clear)
        Start-Sleep -Seconds 120
        $mainUsed = [math]::Round((Get-Process -Id $main.Process.Id).TotalProcessorTime.TotalMilliseconds - $before.main)
        $followerUsed = [math]::Round((Get-Process -Id $follower.Process.Id).TotalProcessorTime.TotalMilliseconds - $before.follower)
        $mainLines = Get-LineCount $main '*'
        $followerLines = Get-LineCount $follower '*'
        Note "two idle minutes while connected: processor time $mainUsed ms on the leader and $followerUsed ms on the follower; console lines $mainLines and $followerLines"
        Assert-Rig ($mainUsed -lt 500 -and $followerUsed -lt 500) 'connected and idle, both use under half a second of processor time in two minutes'

        Close-Rigs @($follower, $main)
    } finally {
        Stop-RigHard $main
        Stop-RigHard $follower
    }
}

try {
    $port = 47971
    foreach ($build in '1.6.20', '2.26.3-x64') {
        if ($Only -and $build -notlike "*$Only*") { continue }
        try {
            Test-Host $build $port
        } catch {
            Assert-Rig $false "$build stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
            Stop-Leftovers
        }
        $port += 10
    }
} catch {
    Assert-Rig $false "scenario stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
} finally {
    Complete-RigRun $Out
}

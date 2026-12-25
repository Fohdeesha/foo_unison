#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [string]$From = '0.8.0'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$port = 48571
$three = 'Moved', 'Removed', 'Added'
$released = Join-Path $Out 'released'
$absent = @{}
$kept = @{}
$say.Listening = 'Listening on*port {0}.*'

function Use-Released($rig) {
    $folder = if ($rig.Platform -eq 'x64') { Join-Path $released 'x64' } else { $released }
    Add-RigComponent $rig (Join-Path $folder 'foo_unison.dll')
}

function Get-Version($rig) {
    foreach ($line in (Invoke-Driver $rig 'components')) {
        $parts = $line -split "`t"
        if ($parts[0] -like 'foo_unison*' -and $parts[0] -notlike '*testdriver*') { return $parts[2] }
    }
    return 'none'
}

function Start-Version($rig, [bool]$old) {
    if ($old) { Use-Released $rig } else { Add-Unison $rig }
    Assert-Rig ((Start-Rig $rig) -ge 0) "$($rig.Name) started"
    $version = Get-Version $rig
    Assert-Rig (($version -eq $From) -eq $old -and $version -ne 'none') "$($rig.Name) runs version $version"
}

function New-Released([string]$name, [string]$build) {
    $rig = New-Rig $name $build
    Start-Version $rig $true
    Assert-Rig (Close-RigFirstRunDialog $rig) "${name}: closed the first-run appearance dialog"
    return $rig
}

function Wait-Connected($rig) {
    $script:connection = ''
    $connected = Wait-RigUntil { $script:connection = Read-Status $rig; $script:connection -like $say.Connected } 60
    Assert-Rig $connected "$($rig.Name) follows without being set up again: '$($script:connection)'"
}

function Assert-Everything($follower, [string]$what, [double]$seconds = 45) {
    $script:differs = 'never compared'
    $same = Wait-RigUntil {
        $mirrors = @((Get-Lists $leader) | Where-Object { $absent[$follower.Name] -cnotcontains $_.Name } | ForEach-Object {
            $paths = if ($kept[$follower.Name].ContainsKey($_.Name)) { $kept[$follower.Name][$_.Name] } else { $_.Paths }
            [pscustomobject]@{ Name = $_.Name; Paths = $paths }
        })
        $script:differs = Get-RigFollowerDifference $mirrors $follower.Own (Get-Lists $follower)
        $script:differs -eq ''
    } $seconds
    Assert-Rig $same "$($follower.Name): $what$(Show-Difference $script:differs)"
}

function Assert-Waiting($follower, [int]$count) {
    $script:asked = ''
    $right = Wait-RigUntil { $script:asked = Read-Status $follower; $script:asked -like ($say.Waiting -f $count) } 30
    Assert-Rig $right "$($follower.Name): $count decisions wait: '$($script:asked)'"
}

function Assert-Backups($follower, [int]$deleting) {
    $made = (Find-Backups $follower $reason.Following).Count
    $saved = (Find-Backups $follower $reason.Deleting).Count
    Assert-Rig ($made -eq 1 -and $saved -eq $deleting) "$($follower.Name): no other backups than there have to be ($made before following, $saved before deleting mirrors)"
}

function Add-ToThree([int]$number, [object[]]$rigs) {
    foreach ($name in $three) { Add-Items $leader (Find-Index $leader $name) (Tracks $name $number) }
    foreach ($rig in $rigs) {
        $own = $kept[$rig.Name]
        $own['Moved'] = Tracks 'Moved' (@(5..$number) + @(1..4))
        $own['Removed'] = Tracks 'Removed' (@(1) + @(3..$number))
        $own['Added'] = @(Tracks 'Added' (1..5)) + @(Mine 'added') + @(Tracks 'Added' (6..$number))
    }
}

try {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::ExtractToDirectory((Join-Path $cache "releases\foo_unison-$From.fb2k-component"), $released)
    $leader = New-Released 'update-leader-1.6.20' '1.6.20'
    $first = New-Released 'update-first-1.6.20' '1.6.20'
    $second = New-Released 'update-second-2.26.3-x64' '2.26.3-x64'
    $followers = @($first, $second)
    foreach ($n in 1..12) { $name = 'Plain {0:D2}' -f $n; [void](Add-Playlist $leader $name (Tracks $name (1..5))) }
    foreach ($name in $three) { [void](Add-Playlist $leader $name (Tracks $name (1..5))) }
    foreach ($name in 'Refused', 'Waits 1', 'Waits 2', 'Hidden') { [void](Add-Playlist $leader $name (Tracks $name (1..3))) }
    foreach ($follower in $followers) {
        [void](Add-Playlist $follower 'Mine' @((Mine 'm1'), (Mine 'm2')))
        foreach ($name in 'Waits 1', 'Waits 2') { [void](Add-Playlist $follower $name @(Mine $name)) }
        $absent[$follower.Name] = [string[]]@('Waits 1', 'Waits 2')
        $shared = [string[]]@((Get-Heads $leader) | Where-Object { $absent[$follower.Name] -cnotcontains $_.Name } | ForEach-Object { $_.Name })
        $follower.Own = @((Get-Lists $follower) | Where-Object { $shared -cnotcontains $_.Name })
        $kept[$follower.Name] = @{}
    }
    Set-Leader $leader $port
    foreach ($follower in $followers) { Set-Follower $follower $port }

    Write-Rig "---- all three on $From, with changes of the followers in their mirrors"
    foreach ($follower in $followers) {
        Assert-Everything $follower 'every playlist of the leader arrived but the two to decide'
        Assert-Waiting $follower 2
        [void](Invoke-Driver $follower 'moveitem' @("$(Find-Index $follower 'Moved' 'mirror')", '4', '0'))
        [void](Invoke-Driver $follower 'removeitems' @("$(Find-Index $follower 'Removed' 'mirror')", '1', '1'))
        Add-Items $follower (Find-Index $follower 'Added' 'mirror') @(Mine 'added')
        [void](Invoke-Driver $follower 'remove' @("$(Find-Index $follower 'Refused' 'mirror')"))
        [void](Invoke-Driver $follower 'rename' @("$(Find-Index $follower 'Plain 12' 'mirror')", 'My twelve'))
        [void](Wait-RigUntil { (Test-List $follower 'My twelve' 'own') -and (Test-List $follower 'Plain 12' 'mirror') } 20)
        $follower.Own = @($follower.Own) + @(Find-Lists $follower 'My twelve' 'own')
        $absent[$follower.Name] += 'Refused'
    }
    Start-Sleep -Seconds 4
    Add-ToThree 6 $followers
    foreach ($follower in $followers) { Assert-Everything $follower 'its changes are kept, the deleted mirror is gone and the renamed one is its own' }

    Write-Rig '---- the first follower is updated while the leader goes on'
    Assert-Rig (Stop-Rig $first).Clean "$($first.Name) closes cleanly"
    Add-Items $leader (Find-Index $leader 'Plain 01') (Tracks 'Plain 01' 6)
    [void](Invoke-Driver $leader 'remove' @("$(Find-Index $leader 'Plain 02')"))
    [void](Invoke-Driver $leader 'rename' @("$(Find-Index $leader 'Plain 03')", 'Plain 03 renamed'))
    [void](Add-Playlist $leader 'New 1' (Tracks 'New 1' (1..3)))
    Add-ToThree 7 $followers
    Start-Version $first $false
    Wait-Connected $first
    foreach ($follower in $followers) {
        Assert-Everything $follower 'all is as it was, with the changes the leader made'
        Assert-Waiting $follower 2
        Assert-Backups $follower 1
    }

    Write-Rig '---- the leader is updated: one follower has the new version, the other the old one'
    $ids = @((Get-Heads $leader) | ForEach-Object { "$($_.Name)=$($_.LeaderId)" })
    Assert-Rig (Stop-Rig $leader).Clean "$($leader.Name) closes cleanly"
    Start-Version $leader $false
    Assert-Rig (Wait-RigUntil { (Read-Status $leader) -like ($say.Listening -f $port) } 45) "$($leader.Name) shares again without being set up again: '$(Read-Status $leader)'"
    $now = @((Get-Heads $leader) | ForEach-Object { "$($_.Name)=$($_.LeaderId)" })
    Assert-Rig (($ids -join '|') -ceq ($now -join '|')) "$($leader.Name): its playlists have the ids they had"
    foreach ($follower in $followers) { Wait-Connected $follower }
    Add-ToThree 8 $followers
    [void](Add-Playlist $leader 'New 2' (Tracks 'New 2' (1..3)))
    foreach ($follower in $followers) { Assert-Everything $follower 'the changes of the updated leader arrive' }

    Write-Rig '---- a shared playlist goes on the never-sync list of the updated leader'
    Assert-Rig (Open-UnisonPage $leader) "$($leader.Name): the page opens"
    Assert-Rig ((Set-PageTyped $leader $idIgnore "$defaultIgnore`r`nHidden") -and (Push-RigApply $leader)) "$($leader.Name): 'Hidden' put on the never-sync list"
    Assert-Rig (Close-UnisonPage $leader) "$($leader.Name): the page closes"
    Assert-Rig (Wait-RigUntil { Test-List $first 'Hidden' 'own' } 30) "$($first.Name): 'Hidden' is its own now"
    $first.Own = @($first.Own) + @(Find-Lists $first 'Hidden' 'own')
    $absent[$first.Name] += 'Hidden'
    Start-Sleep -Seconds 4
    Assert-Everything $first 'and nothing else changed'
    Assert-Everything $second 'the older version leaves its mirror as it is'
    foreach ($follower in $followers) {
        Assert-Waiting $follower 2
        Assert-Backups $follower 1
    }

    Write-Rig '---- the second follower is updated too'
    Assert-Rig (Stop-Rig $second).Clean "$($second.Name) closes cleanly"
    Start-Version $second $false
    Wait-Connected $second
    Assert-Rig (Wait-RigUntil { Test-List $second 'Hidden' 'own' } 30) "$($second.Name): 'Hidden' is its own now"
    $second.Own = @($second.Own) + @(Find-Lists $second 'Hidden' 'own')
    $absent[$second.Name] += 'Hidden'
    Assert-Everything $second 'all is as it was'
    Assert-Waiting $second 2
    Assert-Backups $second 1

    Write-Rig '---- what waited is answered, and what was deleted is mirrored again'
    foreach ($follower in $followers) {
        Open-Decisions $follower
        Assert-Rig (Wait-RigUntil { (Get-Clashes $follower) -eq 2 } 15) "$($follower.Name): the two decisions are listed"
        Assert-Rig ((Get-SkippedNames $follower) -ccontains 'Refused') "$($follower.Name): the mirror deleted before the update is listed as not mirrored here"
        Assert-Rig (Push-AnswerFor $follower $idClashList 'Waits 1' $idReplace) "$($follower.Name): Replace mine for 'Waits 1'"
        Assert-Rig (Push-AnswerFor $follower $idSkippedList 'Refused' $idAgain) "$($follower.Name): Mirror again for 'Refused'"
        Assert-Rig (Close-Decisions $follower) "$($follower.Name): the decisions window closes"
        $absent[$follower.Name] = [string[]]@('Waits 2', 'Hidden')
        $follower.Own = @($follower.Own | Where-Object { $_.Name -cne 'Waits 1' })
        Assert-Everything $follower 'both are mirrors now'
        Assert-Waiting $follower 1
    }

    Write-Rig "---- the second follower goes back to $From"
    Assert-Rig (Stop-Rig $second).Clean "$($second.Name) closes cleanly"
    Start-Version $second $true
    Wait-Connected $second
    Assert-Everything $second 'all is as it was'
    Add-ToThree 9 $followers
    foreach ($follower in $followers) { Assert-Everything $follower 'the next changes of the leader arrive' }
    Close-Rigs (@($leader) + $followers)
} catch {
    Assert-Rig $false "update stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'update-stopped.png')
} finally {
    Complete-RigRun $Out
}

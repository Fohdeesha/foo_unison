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
$mirrorProperty = '9B526E5C-C5B7-4FE6-B2E7-C4DDFC882998'
$leaderIdProperty = '647A018B-05AA-4232-A7B3-6BD03BBD55EB'
$cache = Join-Path $root 'cache'
$bin = Join-Path $root 'build\bin'
$port = 48171
$spaced = ' Spaced '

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

function Get-Playlists($rig) {
    $lists = New-Object System.Collections.Generic.List[object]
    $lines = Invoke-Driver $rig 'list' @($mirrorProperty, $leaderIdProperty) 60
    foreach ($line in $lines) {
        $parts = $line -split "`t"
        if ($parts[0] -eq 'P') {
            $lists.Add([pscustomobject]@{ Index = [int]$parts[1]; Name = $parts[2]; Count = [int]$parts[3]; Mirror = $false; LeaderId = '' })
        } elseif ($parts[0] -eq 'X' -and $lists.Count -gt 0) {
            if ($parts[1] -eq $mirrorProperty) { $lists[$lists.Count - 1].Mirror = $true }
            if ($parts[1] -eq $leaderIdProperty) { $lists[$lists.Count - 1].LeaderId = $parts[2] }
        }
    }
    return , $lists.ToArray()
}

function Find-Named($rig, [string]$name) {
    return , @((Get-Playlists $rig) | Where-Object { $_.Name -ceq $name })
}

$all = @()
try {
    $leader = New-Instance 'notwanted-leader-2.26.3-x64' 'foobar2000-x64_v2.26.3.exe' 'x64'
    $one = New-Instance 'notwanted-follower-1.6.20' 'foobar2000_v1.6.20.exe' 'Win32'
    $two = New-Instance 'notwanted-follower-2.26.3-x86' 'foobar2000_v2.26.3.exe' 'Win32'
    $all = @($leader, $one, $two)
    $followers = @($one, $two)

    foreach ($name in @($spaced, 'Plain')) {
        $index = (Invoke-Driver $leader 'create' @($name))[0]
        [void](Invoke-Driver $leader 'additems' @("$index", 'end', "0`tfile://D:\Music\NotWanted\$($name.Trim())\01.flac"))
    }
    Assert-Rig (Open-UnisonPage $leader) 'leader: the page opens'
    Assert-Rig ((Set-PageChoice $leader $idRole 1) -and (Set-PageText $leader $idPort "$port") -and (Push-RigApply $leader)) 'leader: Leader applied'
    Assert-Rig (Wait-Until { (Get-PageText $leader $idStatus) -like "Listening on port $port.*" } 20) "leader listens: '$(Get-PageText $leader $idStatus)'"
    Assert-Rig (Close-UnisonPage $leader) 'leader: the page closes'
    foreach ($follower in $followers) {
        Assert-Rig (Open-UnisonPage $follower) "$($follower.Name): the page opens"
        $done = Set-PageChoice $follower $idRole 2
        Start-Sleep -Seconds 3
        $done = (Set-PageChoice $follower $idMain 0) -and (Set-PageText $follower $idAddress "127.0.0.1:$port") -and $done
        Assert-Rig ($done -and (Push-RigApply $follower)) "$($follower.Name): Follower applied"
        Assert-Rig (Wait-Until { (Get-PageText $follower $idStatus) -like 'Connected to *' } 30) "$($follower.Name) follows: '$(Get-PageText $follower $idStatus)'"
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
        Assert-Rig (Wait-Until { (Find-Named $follower $spaced).Count -eq 1 -and (Find-Named $follower 'Plain').Count -eq 1 } 20) "$($follower.Name): both mirrors arrived, the name with outer spaces exactly"
    }

    Write-Rig '---- each follower deletes the mirror whose name has outer spaces, and is closed and started again'
    foreach ($follower in $followers) {
        $mirror = @(Find-Named $follower $spaced)
        Assert-Rig ($mirror.Count -eq 1 -and $mirror[0].Mirror) "$($follower.Name): the spaced mirror carries its tag"
        [void](Invoke-Driver $follower 'remove' @("$($mirror[0].Index)"))
    }
    Start-Sleep -Seconds 3
    foreach ($follower in $followers) {
        $stopped = Stop-Rig $follower
        Assert-Rig $stopped.Clean "$($follower.Name) closes cleanly"
        Assert-Rig ((Start-Rig $follower) -ge 0) "$($follower.Name) started again"
    }
    foreach ($follower in $followers) {
        Assert-Rig (Open-UnisonPage $follower) "$($follower.Name): the page opens after the restart"
        Assert-Rig (Wait-Until { (Get-PageText $follower $idStatus) -like 'Connected to *' } 30) "$($follower.Name) reconnected after the restart: '$(Get-PageText $follower $idStatus)'"
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
    }
    Start-Sleep -Seconds 4
    foreach ($follower in $followers) { Assert-Rig ((Find-Named $follower $spaced).Count -eq 0) "$($follower.Name): the deleted mirror stayed gone after the restart" }

    Write-Rig '---- the leader loses that playlist''s id and gives it a new one'
    $leaderLists = @(Find-Named $leader $spaced)
    Assert-Rig ($leaderLists.Count -eq 1 -and $leaderLists[0].LeaderId -ne '') 'leader: the spaced playlist has an id'
    $oldId = $leaderLists[0].LeaderId
    [void](Invoke-Driver $leader 'removeprop' @("$($leaderLists[0].Index)", $leaderIdProperty))
    [void](Invoke-Driver $leader 'additems' @("$($leaderLists[0].Index)", 'end', "0`tfile://D:\Music\NotWanted\Spaced\02.flac"))
    Assert-Rig (Wait-Until { $list = @(Find-Named $leader $spaced); $list.Count -eq 1 -and $list[0].LeaderId -ne '' -and $list[0].LeaderId -ne $oldId } 20) 'leader: the spaced playlist got a new id'
    [void](Invoke-Driver $leader 'additems' @("$((Find-Named $leader 'Plain')[0].Index)", 'end', "0`tfile://D:\Music\NotWanted\Plain\02.flac"))
    foreach ($follower in $followers) {
        $inStep = Wait-Until { $plain = Find-Named $follower 'Plain'; $plain.Count -eq 1 -and $plain[0].Count -eq 2 } 30
        Assert-Rig $inStep "$($follower.Name): still in step with the leader"
        if (-not $inStep) {
            foreach ($list in (Get-Playlists $follower)) { Write-Rig "note: $($follower.Name) has '$($list.Name)' with $($list.Count) tracks, mirror $($list.Mirror)" }
            foreach ($list in (Get-Playlists $leader)) { Write-Rig "note: the leader has '$($list.Name)' with $($list.Count) tracks, id $($list.LeaderId)" }
            if (Open-UnisonPage $follower) { Write-Rig "note: $($follower.Name) page: $(Get-PageText $follower $idStatus)"; [void](Close-UnisonPage $follower) }
            $console = Invoke-Driver $follower 'console'
            foreach ($line in $console) { Write-Rig "note: $($follower.Name) console: $line" }
        }
        Start-Sleep -Seconds 2
        Assert-Rig ((Find-Named $follower $spaced).Count -eq 0) "$($follower.Name): the deleted mirror stays gone under its new id (its name, outer spaces included, still pairs it)"
    }

    foreach ($rig in $all) {
        $stopped = Stop-Rig $rig
        Assert-Rig $stopped.Clean "$($rig.Name) closes cleanly ($($stopped.Milliseconds) ms, exit code $($stopped.ExitCode))"
        Assert-Rig ((Get-RigCrashReports $rig).Count -eq 0) "$($rig.Name): no crash report"
    }
} catch {
    Assert-Rig $false "notwanted stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'notwanted-stopped.png')
} finally {
    foreach ($rig in $all) { Stop-RigHard $rig }
    Complete-RigRun $Out
}

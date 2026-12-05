#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [Parameter(Mandatory = $true)][string]$LeaderAddress,
    [Parameter(Mandatory = $true)][string]$ClashFile,
    [string]$Install = 'C:\Program Files (x86)\foobar2000'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$idRole = 1101
$idStatus = 1106
$idMain = 1109
$idAddress = 1112
$mirrorProperty = '9B526E5C-C5B7-4FE6-B2E7-C4DDFC882998'
$profileDir = Join-Path $env:APPDATA 'foobar2000'
$backups = Join-Path $profileDir 'unison-backups'
$ClashName = ([IO.File]::ReadAllLines($ClashFile, [Text.Encoding]::UTF8))[0]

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

function Read-Lists([string[]]$lines) {
    $lists = New-Object System.Collections.Generic.List[object]
    $current = $null
    foreach ($line in $lines) {
        if ($line.StartsWith("P`t")) {
            $parts = $line -split "`t"
            $current = [pscustomobject]@{ Index = [int]$parts[1]; Name = $parts[2]; Count = [int]$parts[3]; Mirror = $false; Entries = New-Object System.Collections.Generic.List[string] }
            $lists.Add($current)
        } elseif ($line.StartsWith("X`t") -and $current) {
            $current.Mirror = $true
        } elseif ($line.StartsWith("E`t") -and $current) {
            $current.Entries.Add($line)
        }
    }
    return , $lists.ToArray()
}

function Get-Lists($rig) {
    $lines = Invoke-Driver $rig 'dump' @($mirrorProperty) 120
    return , (Read-Lists $lines)
}

function Get-Own($lists) {
    return , @($lists | Where-Object { -not $_.Mirror })
}

function Get-Signature($lists) {
    return (@($lists | ForEach-Object { $_.Name + "`n" + ($_.Entries -join "`n") }) -join "`n--`n")
}

function Get-Mirror($rig, [string]$name) {
    $found = @((Get-Lists $rig) | Where-Object { $_.Mirror -and $_.Name -ceq $name })
    if ($found.Count -eq 0) { return $null }
    return $found[0]
}

function Get-BackupFolders([string]$reason) {
    if (-not (Test-Path $backups)) { return , @() }
    return , @(Get-ChildItem $backups -Directory | Where-Object { $_.Name -like "* $reason*" -and $_.Name -notlike '*.writing' })
}

$rig = [pscustomobject]@{
    Name = 'robot-production'
    Dir = $Install
    Exe = Join-Path $Install 'foobar2000.exe'
    Profile = $profileDir
    Driver = Join-Path $profileDir 'unison-testdriver'
    Platform = 'Win32'
    Process = $null
    Counter = 0
}

try {
    if (Get-Process foobar2000 -ErrorAction SilentlyContinue) { throw 'foobar2000 is running, so the test does not start it' }
    Assert-Rig ((Start-Rig $rig) -ge 0) 'the installed foobar2000 started with the component'
    $before = Get-Lists $rig
    $own = Get-Own $before
    Note "this foobar2000 holds $($before.Count) playlists, $(@($before | Where-Object { $_.Mirror }).Count) of them tagged as mirrors"
    Assert-Rig (@($own | Where-Object { $_.Name -ceq $ClashName }).Count -ge 1) "a playlist of its own is named '$ClashName'"
    $existingFollowing = (Get-BackupFolders 'before following').Count

    Write-Rig '---- Follower of the leader on the build VM'
    Assert-Rig (Open-UnisonPage $rig) 'the Unison page opens'
    [void](Invoke-Driver $rig 'stall' @('start'))
    $done = Set-PageChoice $rig $idRole 2
    Start-Sleep -Seconds 3
    $found = Get-PageChoiceCount $rig $idMain
    Note "the search lists $found choices: $(Get-PageText $rig $idStatus)"
    $done = (Set-PageChoice $rig $idMain 0) -and (Set-PageText $rig $idAddress $LeaderAddress) -and $done
    Assert-Rig ($done -and (Push-RigApply $rig)) 'Follower applied'
    Assert-Rig (Wait-Until { (Get-PageText $rig $idStatus) -like '*Connected to *' } 60) "connected: '$(Get-PageText $rig $idStatus)'"
    $synced = Wait-Until {
        $a = Get-Mirror $rig 'Unison A'; $b = Get-Mirror $rig 'Unison B'; $c = Get-Mirror $rig 'Unison C'
        $a -and $b -and $c -and $a.Count -eq 10 -and $b.Count -eq 5 -and $c.Count -eq 3
    } 120
    Assert-Rig $synced 'the three playlists of the leader arrived with their tracks'
    Assert-Rig (Wait-Until { (Get-PageText $rig $idStatus) -like '*Waiting for your decision: 1*' } 30) "the same-named playlist waits for a decision: '$(Get-PageText $rig $idStatus)'"
    Save-RigScreenshot (Join-Path $Out 'follower-1-page.png')
    Assert-Rig (Close-UnisonPage $rig) 'the page closes'
    $following = Get-BackupFolders 'before following'
    Assert-Rig ($following.Count -eq $existingFollowing + 1) 'one new "before following" backup'
    if ($following.Count -gt 0) {
        $newest = $following | Sort-Object Name | Select-Object -Last 1
        $files = @(Get-ChildItem $newest.FullName -Filter '*.fpl').Count
        Note "backup $($newest.Name): $files files"
        Assert-Rig ($files -eq $before.Count) "the backup holds every playlist ($files of $($before.Count))"
    }
    $now = Get-Lists $rig
    Assert-Rig ((Get-Signature (Get-Own $now)) -ceq (Get-Signature $own)) 'every playlist of its own is exactly as before, the same-named one included'

    Write-Rig '---- a track removed from a mirror here'
    $a = Get-Mirror $rig 'Unison A'
    $removed = $a.Entries[1]
    [void](Invoke-Driver $rig 'removeitems' @("$($a.Index)", '1', '1'))
    Start-Sleep -Seconds 5
    $copies = @((Get-Lists $rig) | Where-Object { $_.Name -like 'Unison A (local*' })
    Assert-Rig ($copies.Count -eq 0) 'the removal is kept in the mirror without a local copy'
    Assert-Rig (Wait-Until { $m = Get-Mirror $rig 'Unison A'; $m -and $m.Count -eq 10 -and -not $m.Entries.Contains($removed) } 180) 'the leader''s added track arrived and the removed track stays out'
    Assert-Rig (Wait-Until { -not (Get-Mirror $rig 'Unison B') } 180) 'the mirror the leader deleted is gone'
    Assert-Rig (Wait-Until { (Get-BackupFolders 'before deleting mirrors').Count -ge 1 } 30) 'it was saved to a backup before it went'

    $first = (Invoke-Driver $rig 'stall' @('read'))[0] -replace "`t", ' '
    Note "longest pause of the main thread from Apply through the first sync, the backups, the kept removal and the deleted mirror: $first"

    Write-Rig '---- closed and started again'
    $stopped = Stop-Rig $rig
    Assert-Rig $stopped.Clean "foobar2000 closes cleanly ($($stopped.Milliseconds) ms)"
    Assert-Rig ((Start-Rig $rig) -ge 0) 'started again'
    Assert-Rig (Open-UnisonPage $rig) 'the page opens'
    [void](Invoke-Driver $rig 'stall' @('start'))
    Assert-Rig (Wait-Until { (Get-PageText $rig $idStatus) -like '*Connected to *' } 60) "connected again: '$(Get-PageText $rig $idStatus)'"
    Start-Sleep -Seconds 5
    $m = Get-Mirror $rig 'Unison A'
    Assert-Rig ($m -and $m.Count -eq 10 -and -not $m.Entries.Contains($removed)) 'the kept removal survived the restart'
    Assert-Rig ((Get-BackupFolders 'before following').Count -eq $existingFollowing + 1) 'no second "before following" backup after the restart'
    $stall = (Invoke-Driver $rig 'stall' @('read'))[0] -replace "`t", ' '
    Note "longest pause of the main thread after the restart, while it connected again and checked every mirror: $stall"
    foreach ($line in (Invoke-Driver $rig 'console' @())) { if ($line -match 'Unison') { Note "console: $line" } }
    Assert-Rig ((Set-PageChoice $rig $idRole 0) -and (Push-RigApply $rig)) 'Off applied'
    Assert-Rig (Close-UnisonPage $rig) 'the page closes'
    $final = Get-Lists $rig
    Assert-Rig ((Get-Signature (Get-Own $final)) -ceq (Get-Signature $own)) 'its own playlists are still exactly as before'
    $stopped = Stop-Rig $rig
    Assert-Rig $stopped.Clean "foobar2000 closes cleanly ($($stopped.Milliseconds) ms)"
} catch {
    Assert-Rig $false "robot follower stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'follower-stopped.png')
    if ($rig.Process -and -not $rig.Process.HasExited) { [void](Stop-Rig $rig) }
} finally {
    Complete-RigRun $Out
}

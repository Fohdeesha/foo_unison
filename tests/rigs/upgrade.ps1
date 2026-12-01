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
$mainProperty = '647A018B-05AA-4232-A7B3-6BD03BBD55EB'
$cache = Join-Path $root 'cache'
$bin = Join-Path $root 'build\bin'
$port = 48251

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

function New-Instance([string]$name, [string]$installer, [string]$platform, [string]$profileFrom = '') {
    $rig = New-Rig -Root (Join-Path $root 'rigs') -Name $name -Installer (Join-Path $cache $installer) -Platform $platform
    Add-RigComponent $rig (Join-Path $bin "$platform\foo_unison_testdriver.dll")
    Add-RigComponent $rig (Join-Path $bin "$platform\foo_unison.dll")
    if ($profileFrom) {
        New-Item -ItemType Directory -Force $rig.Profile | Out-Null
        Copy-Item (Join-Path $profileFrom '*') $rig.Profile -Recurse -Force
        Remove-Item (Join-Path $rig.Profile 'running') -Force -ErrorAction SilentlyContinue
        Remove-Item (Join-Path $rig.Profile 'unison-testdriver') -Recurse -Force -ErrorAction SilentlyContinue
    }
    Assert-Rig ((Start-Rig $rig 90) -ge 0) "$name started"
    [void](Close-RigFirstRunDialog $rig)
    return $rig
}

function Get-Lists($rig) {
    $lists = New-Object System.Collections.Generic.List[object]
    $current = $null
    foreach ($line in (Invoke-Driver $rig 'dump' @($mirrorProperty, $mainProperty) 120)) {
        $parts = $line -split "`t"
        if ($parts[0] -eq 'P') {
            $current = [pscustomobject]@{ Index = [int]$parts[1]; Name = $parts[2]; Mirror = $false; MainId = ''; Entries = New-Object System.Collections.Generic.List[string] }
            $lists.Add($current)
        } elseif ($parts[0] -eq 'X' -and $current) {
            if ($parts[1] -eq $mirrorProperty) { $current.Mirror = $true } else { $current.MainId = $parts[2] }
        } elseif ($parts[0] -eq 'E' -and $current) {
            $current.Entries.Add(($line -replace '\\\\', '\'))
        }
    }
    return ,$lists.ToArray()
}

function Get-Difference($main, $follower, [string]$skip, [string[]]$absent) {
    $expected = [string[]]@((Get-Lists $main) | Where-Object { $absent -notcontains $_.Name } | ForEach-Object { $_.Name + "`n" + ($_.Entries -join "`n") })
    $mirrors = [string[]]@((Get-Lists $follower) | Where-Object { $_.Mirror } | ForEach-Object { $_.Name + "`n" + ((@($_.Entries) | Where-Object { -not $skip -or -not $_.EndsWith($skip) }) -join "`n") })
    [Array]::Sort($expected, [StringComparer]::Ordinal)
    [Array]::Sort($mirrors, [StringComparer]::Ordinal)
    if (($expected -join "`r") -ceq ($mirrors -join "`r")) { return '' }
    return "leader: $(@($expected | ForEach-Object { ($_ -split "`n")[0] }) -join ', ') / mirrors: $(@($mirrors | ForEach-Object { ($_ -split "`n")[0] }) -join ', ')"
}

function Find-Index($rig, [string]$name, [bool]$mirror) {
    foreach ($list in (Get-Lists $rig)) { if ($list.Name -ceq $name -and $list.Mirror -eq $mirror) { return $list.Index } }
    throw "no playlist $name on $($rig.Name)"
}

function Add-Playlist($rig, [string]$name, [int]$count) {
    $index = (Invoke-Driver $rig 'create' @($name))[0]
    $lines = @(for ($i = 0; $i -lt $count; $i++) { "0`tfile://D:\Music\Upgrade\$name\$i.flac" })
    if ($lines.Count -gt 0) { [void](Invoke-Driver $rig 'additems' (@($index, 'end') + $lines)) }
}

function Set-Leader($rig) {
    Assert-Rig (Open-UnisonPage $rig) "$($rig.Name): the page opens"
    Assert-Rig ((Set-PageChoice $rig $idRole 1) -and (Set-PageText $rig $idPort "$port") -and (Push-RigApply $rig)) "$($rig.Name): Leader applied"
    Assert-Rig (Wait-Until { (Get-PageText $rig $idStatus) -like "Listening on port $port.*" } 30) "$($rig.Name) listens: '$(Get-PageText $rig $idStatus)'"
    Assert-Rig (Close-UnisonPage $rig) "$($rig.Name): the page closes"
}

function Set-Follower($rig) {
    Assert-Rig (Open-UnisonPage $rig) "$($rig.Name): the page opens"
    $done = (Set-PageChoice $rig $idRole 2) -and (Set-PageChoice $rig $idMain 0) -and (Set-PageText $rig $idAddress "127.0.0.1:$port")
    Assert-Rig ($done -and (Push-RigApply $rig)) "$($rig.Name): Follower applied"
    Assert-Rig (Wait-Until { (Get-PageText $rig $idStatus) -like 'Connected to *' } 30) "$($rig.Name) follows: '$(Get-PageText $rig $idStatus)'"
    Assert-Rig (Close-UnisonPage $rig) "$($rig.Name): the page closes"
}

function Show-Console($rig, [string]$what) {
    $lines = @((Invoke-Driver $rig 'console' @('clear') 20) | Where-Object { $_ -like '*Unison*' } | ForEach-Object { ($_ -split "`t", 2)[1] })
    foreach ($line in $lines) { Note "${what}: $($rig.Name): $line" }
    return ,$lines
}

function Get-Status($rig) {
    if (-not (Open-UnisonPage $rig)) { Assert-Rig $false "$($rig.Name): the page opens to read its status" }
    $text = Get-PageText $rig $idStatus
    if (-not (Close-UnisonPage $rig)) { Assert-Rig $false "$($rig.Name): the page closes after its status was read" }
    return $text
}

$all = @()
try {
    Write-Rig '---- a 1.6.20 follower whose profile is taken up by 2.26.3 x86 and by 2.26.3 x64'
    $leader = New-Instance 'up-leader-2x64' 'foobar2000-x64_v2.26.3.exe' 'x64'
    $all += $leader
    foreach ($name in 'Alpha', 'Beta', 'Gamma', 'Delta') { Add-Playlist $leader $name 8 }
    Set-Leader $leader
    $old = New-Instance 'up-follower-1.6.20' 'foobar2000_v1.6.20.exe' 'Win32'
    $all += $old
    Set-Follower $old
    Assert-Rig (Wait-Until { (Get-Difference $leader $old '' @()) -eq '' } 60) "$($old.Name) mirrors the leader"
    $mine = 'file://D:\Music\Upgrade\mine.flac'
    [void](Invoke-Driver $old 'additems' @("$(Find-Index $old 'Alpha' $true)", '2', "0`t$mine"))
    [void](Invoke-Driver $old 'remove' @("$(Find-Index $old 'Delta' $true)"))
    Start-Sleep -Seconds 4
    $before = Get-Lists $old
    Assert-Rig (@($before | Where-Object { $_.Name -like '*(local*' }).Count -eq 0) "$($old.Name): the added track is kept in the mirror and the deleted mirror is gone"
    [void](Show-Console $old 'before the upgrade')
    $stopped = Stop-Rig $old
    Assert-Rig $stopped.Clean "$($old.Name) closed cleanly"

    $x86 = $null
    foreach ($target in @(@{ name = 'up-follower-2x86'; installer = 'foobar2000_v2.26.3.exe'; platform = 'Win32'; from = 'old' }, @{ name = 'up-follower-2x64'; installer = 'foobar2000-x64_v2.26.3.exe'; platform = 'x64'; from = 'old' }, @{ name = 'up-follower-x86-to-x64'; installer = 'foobar2000-x64_v2.26.3.exe'; platform = 'x64'; from = 'x86' })) {
        $source = if ($target.from -eq 'x86') { $x86.Profile } else { $old.Profile }
        $new = New-Instance $target.name $target.installer $target.platform $source
        if ($target.name -eq 'up-follower-2x86') { $x86 = $new }
        $all += $new
        $lists = Get-Lists $new
        Note "$($new.Name) after taking up the 1.6.20 profile: $(@($lists | ForEach-Object { "$($_.Name)$(if ($_.Mirror) { ' [mirror]' }) $($_.Entries.Count)" }) -join ', ')"
        Assert-Rig (@($lists | Where-Object { $_.Mirror }).Count -ge 3) "$($new.Name): the mirror tags came through the upgrade ($(@($lists | Where-Object { $_.Mirror }).Count) tagged)"
        $connected = Wait-Until { (Get-Status $new) -like 'Connected to *' } 45
        Assert-Rig $connected "$($new.Name) follows the same leader without being set up again: '$(Get-Status $new)'"
        Start-Sleep -Seconds 6
        Assert-Rig (Wait-Until { (Get-Difference $leader $new $mine @('Delta')) -eq '' } 60) "$($new.Name) is in step, the mirror deleted before the upgrade stays gone ($(Get-Difference $leader $new $mine @('Delta')))"
        $after = Get-Lists $new
        Assert-Rig (@($after | Where-Object { @($_.Entries | Where-Object { $_.EndsWith($mine) }).Count -gt 0 -and $_.Mirror }).Count -eq 1) "$($new.Name): the track added before the upgrade is still in its mirror"
        Assert-Rig (@($after | Where-Object { $_.Name -like '*(local*' }).Count -eq 0) "$($new.Name): no local copy was made"
        $console = Show-Console $new 'after the upgrade'
        Assert-Rig (@($console | Where-Object { $_ -like '*before following*' }).Count -eq 0) "$($new.Name): no second backup before following"
        $stopped = Stop-Rig $new
        Assert-Rig $stopped.Clean "$($new.Name) closed cleanly"
    }
    $stopped = Stop-Rig $leader
    Assert-Rig $stopped.Clean "$($leader.Name) closed cleanly"

    Write-Rig '---- a 1.6.20 leader whose profile is taken up by 2.26.3 x86'
    $oldLeader = New-Instance 'up-leader-1.6.20' 'foobar2000_v1.6.20.exe' 'Win32'
    $all += $oldLeader
    foreach ($name in 'One', 'Two', 'Three', 'Four', 'Five', 'Six') { Add-Playlist $oldLeader $name 6 }
    Set-Leader $oldLeader
    $follower = New-Instance 'up-follower-of-old' 'foobar2000-x64_v2.26.3.exe' 'x64'
    $all += $follower
    Set-Follower $follower
    Assert-Rig (Wait-Until { (Get-Difference $oldLeader $follower '' @()) -eq '' } 60) "$($follower.Name) mirrors the 1.6.20 leader"
    $ids = @((Get-Lists $oldLeader) | ForEach-Object { "$($_.Name)=$($_.MainId)" })
    $mineToo = 'file://D:\Music\Upgrade\mine too.flac'
    [void](Invoke-Driver $follower 'additems' @("$(Find-Index $follower 'Two' $true)", 'end', "0`t$mineToo"))
    Start-Sleep -Seconds 3
    [void](Show-Console $follower 'before the leader upgrade')
    $stopped = Stop-Rig $oldLeader
    Assert-Rig $stopped.Clean "$($oldLeader.Name) closed cleanly"
    $newLeader = New-Instance 'up-leader-2x86' 'foobar2000_v2.26.3.exe' 'Win32' $oldLeader.Profile
    $all += $newLeader
    $idsAfter = @((Get-Lists $newLeader) | ForEach-Object { "$($_.Name)=$($_.MainId)" })
    Note "playlist ids before the upgrade: $($ids -join ', ')"
    Note "playlist ids after the upgrade: $($idsAfter -join ', ')"
    $listening = Wait-Until { (Get-Status $newLeader) -like "Listening on port $port.*" } 45
    Assert-Rig $listening "$($newLeader.Name) is the leader again without being set up again: '$(Get-Status $newLeader)'"
    $synced = Wait-Until { (Get-Difference $newLeader $follower $mineToo @()) -eq '' -and (Get-Status $follower) -like 'Connected to *' } 90
    Assert-Rig $synced "$($follower.Name) follows the upgraded leader and is in step: '$(Get-Status $follower)' $(Get-Difference $newLeader $follower $mineToo @())"
    $lists = Get-Lists $follower
    Assert-Rig (@($lists | Where-Object { $_.Name -like '*(local*' }).Count -eq 0) "$($follower.Name): no local copy was made"
    Assert-Rig (@($lists | Where-Object { @($_.Entries | Where-Object { $_.EndsWith($mineToo) }).Count -gt 0 }).Count -eq 1) "$($follower.Name): its added track is still there"
    [void](Show-Console $follower 'after the leader upgrade')

    foreach ($rig in $all) {
        if (-not $rig.Process -or $rig.Process.HasExited) { continue }
        $stopped = Stop-Rig $rig
        Assert-Rig $stopped.Clean "$($rig.Name) closes cleanly"
    }
    foreach ($rig in $all) { Assert-Rig ((Get-RigCrashReports $rig).Count -eq 0) "$($rig.Name): no crash report" }
} catch {
    Assert-Rig $false "upgrade stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'upgrade-stopped.png')
} finally {
    foreach ($rig in $all) { Stop-RigHard $rig }
    Complete-RigRun $Out
}

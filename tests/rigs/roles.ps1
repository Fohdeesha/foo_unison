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
$idPort = 1103
$idStatus = 1106
$idMain = 1109
$idAddress = 1112
$idDecisions = 1116
$idBackups = 1117
$idDeleteText = 1205
$idDeleteYes = 1206
$idDeleteNo = 1207
$decisions = 'Unison: playlists waiting'
$mirrorProperty = '9B526E5C-C5B7-4FE6-B2E7-C4DDFC882998'
$cache = Join-Path $root 'cache'
$bin = Join-Path $root 'build\bin'
$portA = 48051
$portC = 48061
$portB = 48071
$stampPattern = '^\d{4}-\d{2}-\d{2} \d{2}-\d{2}-\d{2} '

function Note($text) { Write-Rig "note: $text" }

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

function Add-Playlist($rig, [string]$name, [string[]]$paths) {
    $index = (Invoke-Driver $rig 'create' @($name))[0]
    if ($paths.Count -gt 0) { [void](Invoke-Driver $rig 'additems' (@($index, 'end') + ($paths | ForEach-Object { "0`t$_" }))) }
    return $index
}

function Remove-Playlist($rig, [string]$name) {
    foreach ($line in (Invoke-Driver $rig 'list')) {
        $parts = $line -split "`t"
        if ($parts[0] -eq 'P' -and $parts[2] -ceq $name) {
            [void](Invoke-Driver $rig 'remove' @($parts[1]))
            return $true
        }
    }
    return $false
}

function Tracks([string]$folder, [int]$count) {
    return @(1..$count | ForEach-Object { "file://D:\Music\$folder\{0:D2}.flac" -f $_ })
}

function Get-Snapshot($rig) {
    $lists = New-Object System.Collections.Generic.List[object]
    $current = $null
    foreach ($line in (Invoke-Driver $rig 'dump' @($mirrorProperty) 60)) {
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

function Show-Snapshot($rig, [string]$label) {
    $text = @((Get-Snapshot $rig) | ForEach-Object { "$($_.Name) [$($_.Entries.Count)$(if ($_.Mirror) { ', mirror' })$(if ($_.Flags -match 'u') { ', autoplaylist' })]" }) -join ' | '
    Note "$($rig.Name) $label`: $text"
}

function Compare-Kept($before, $after, [string[]]$allowedChanges = @(), [string[]]$arrivals = @()) {
    $missing = @()
    $changed = @()
    $retagged = @()
    $extra = @()
    foreach ($old in $before) {
        $same = @($after | Where-Object { $_.Name -ceq $old.Name })
        if ($same.Count -eq 0) { $missing += $old.Name; continue }
        $match = @($same | Where-Object { ($_.Entries -join "`n") -ceq ($old.Entries -join "`n") })
        if ($match.Count -eq 0 -and $allowedChanges -notcontains $old.Name) { $changed += $old.Name }
        if (@($same | Where-Object { $_.Mirror -eq $old.Mirror }).Count -eq 0) { $retagged += "$($old.Name) ($(if ($old.Mirror) { 'was a mirror, is not' } else { 'was not a mirror, is one' }))" }
    }
    $counted = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach ($list in $after) {
        if (-not $counted.Add($list.Name)) { continue }
        $now = @($after | Where-Object { $_.Name -ceq $list.Name }).Count
        $then = @($before | Where-Object { $_.Name -ceq $list.Name }).Count
        if ($now -le $then) { continue }
        if ($then -eq 0 -and $now -eq 1 -and $arrivals -ccontains $list.Name) { continue }
        $extra += "$($list.Name) ($now now, $then before)"
    }
    return [pscustomobject]@{ Missing = $missing; Changed = $changed; Retagged = $retagged; Extra = $extra }
}

function Assert-Kept($rig, $before, [string]$what, [string[]]$allowedChanges = @(), [string[]]$arrivals = @(), [switch]$SameTags) {
    $after = Get-Snapshot $rig
    $result = Compare-Kept $before $after $allowedChanges $arrivals
    Assert-Rig ($result.Missing.Count -eq 0) "${what}: no playlist $($rig.Name) had is missing ($($result.Missing -join ', '))"
    Assert-Rig ($result.Changed.Count -eq 0) "${what}: no playlist $($rig.Name) had has other tracks ($($result.Changed -join ', '))"
    Assert-Rig ($result.Extra.Count -eq 0) "${what}: no playlist was added on $($rig.Name) and none is there twice, except one of each name its leader shares that it did not have ($($result.Extra -join ', '))"
    if ($SameTags) { Assert-Rig ($result.Retagged.Count -eq 0) "${what}: every playlist of $($rig.Name) that was a mirror is still one and none became one, tags included ($($result.Retagged -join ', '))" }
    return $after
}

function Get-Names($rig) {
    return ,[string[]]@((Get-Snapshot $rig) | ForEach-Object { $_.Name })
}

function Set-Role($rig, [int]$role, [int]$port, [string]$address) {
    Assert-Rig (Open-UnisonPage $rig) "$($rig.Name): the page opens"
    $done = Set-PageChoice $rig $idRole $role
    if ($role -eq 1) { $done = (Set-PageText $rig $idPort "$port") -and $done }
    if ($role -eq 2 -and $address) {
        Start-Sleep -Seconds 3
        $done = (Set-PageChoice $rig $idMain 0) -and (Set-PageText $rig $idAddress $address) -and $done
    }
    Assert-Rig ($done -and (Push-RigApply $rig)) "$($rig.Name): role $role applied$(if ($address) { " with address $address" })"
}

function Get-Status($rig) {
    $text = Get-PageText $rig $idStatus
    return $text
}

function Get-Backups($rig) {
    $folders = New-Object System.Collections.Generic.List[object]
    $loose = New-Object System.Collections.Generic.List[string]
    $state = 'folder'
    $current = $null
    $file = $null
    foreach ($line in (Invoke-Driver $rig 'backups' @() 120)) {
        $parts = $line -split "`t"
        switch ($parts[0]) {
            'R' { $state = $parts[1] }
            'B' {
                $current = [pscustomobject]@{ Name = $parts[1]; Files = New-Object System.Collections.Generic.List[object]; Others = New-Object System.Collections.Generic.List[string] }
                $folders.Add($current)
                $file = $null
            }
            'F' {
                $file = [pscustomobject]@{ Name = $parts[1]; Count = [int]$parts[2]; Problem = $parts[3]; Entries = New-Object System.Collections.Generic.List[string] }
                $current.Files.Add($file)
            }
            'E' { if ($file) { $file.Entries.Add($line) } }
            'O' { if ($current) { $current.Others.Add($parts[1]) } else { $loose.Add($parts[1]) } }
        }
    }
    return [pscustomobject]@{ State = $state; Folders = $folders.ToArray(); Loose = $loose.ToArray() }
}

function Find-Backups($rig, [string]$reason) {
    $pattern = '^\d{4}-\d{2}-\d{2} \d{2}-\d{2}-\d{2} ' + [regex]::Escape($reason) + '( \(\d+\))?$'
    return ,@((Get-Backups $rig).Folders | Where-Object { $_.Name -match $pattern })
}

function Show-Backups($rig, [string]$label) {
    $all = Get-Backups $rig
    $text = @($all.Folders | ForEach-Object { "$($_.Name) ($(@($_.Files | ForEach-Object { "$($_.Name):$($_.Count)" }) -join ', '))" }) -join ' | '
    Note "$($rig.Name) backups $label`: $(if ($all.State -ne 'folder') { $all.State } else { $text })"
}

function Assert-BackupOf($folder, $snapshot, [string[]]$names, [string]$what) {
    foreach ($name in $names) {
        $list = @($snapshot | Where-Object { $_.Name -ceq $name })
        $file = @($folder.Files | Where-Object { $_.Name -ceq $name })
        if ($list.Count -ne 1 -or $file.Count -ne 1) {
            Assert-Rig $false "${what}: '$name' is in $($folder.Name) ($($file.Count) files of that name, $($list.Count) playlists)"
            continue
        }
        $same = ($file[0].Problem -eq '-') -and (($file[0].Entries -join "`n") -ceq ($list[0].Entries -join "`n"))
        Assert-Rig $same "${what}: '$name' in '$($folder.Name)' holds the same $($list[0].Entries.Count) tracks ($($file[0].Count) read back$(if ($file[0].Problem -ne '-') { ", $($file[0].Problem)" }))"
    }
}

function Get-ConsoleLines($rig, [string]$part) {
    $lines = Invoke-Driver $rig 'console'
    return ,@($lines | Where-Object { $_.StartsWith("L`t") -and $_ -like "*$part*" } | ForEach-Object { $_.Substring(2) })
}

$all = @()
try {
    $a = New-Instance 'roles-a-1.6.20' 'foobar2000_v1.6.20.exe' 'Win32'
    $b = New-Instance 'roles-b-2.26.3-x86' 'foobar2000_v2.26.3.exe' 'Win32'
    $c = New-Instance 'roles-c-2.26.3-x64' 'foobar2000-x64_v2.26.3.exe' 'x64'
    $all = @($a, $b, $c)

    [void](Add-Playlist $a 'Rock' (Tracks 'Rock' 3))
    [void](Add-Playlist $a 'Jazz' (Tracks 'Jazz' 4))
    [void](Add-Playlist $a 'Same' (Tracks 'Same' 2))
    [void](Add-Playlist $a 'Different' (Tracks 'Different A' 2))
    [void](Add-Playlist $a 'Empty here' @())
    [void](Add-Playlist $a 'Selection' (Tracks 'Selection A' 1))
    $smart = Add-Playlist $a 'Smart' @()
    [void](Invoke-Driver $a 'autoplaylist' @($smart, 'artist HAS a'))
    [void](Add-Playlist $b 'B own' (Tracks 'B own' 2))
    [void](Add-Playlist $c 'Same' (Tracks 'Same' 2))
    [void](Add-Playlist $c 'Different' (Tracks 'Different C' 3))
    [void](Add-Playlist $c 'Empty here' (Tracks 'Filled by C' 3))
    [void](Add-Playlist $c 'Only on C' (Tracks 'Only C' 5))

    Write-Rig '---- A is the leader, B follows it, C is another leader'
    Set-Role $a 1 $portA ''
    Assert-Rig (Wait-Until { (Get-Status $a) -like "Listening on port $portA.*" } 20) "A listens: '$(Get-Status $a)'"
    Assert-Rig (Close-UnisonPage $a) 'A: the page closes'
    Set-Role $c 1 $portC ''
    Assert-Rig (Wait-Until { (Get-Status $c) -like "Listening on port $portC.*" } 20) "C listens: '$(Get-Status $c)'"
    Assert-Rig (Close-UnisonPage $c) 'C: the page closes'
    $bPre = Get-Snapshot $b
    Assert-Rig ((Get-Backups $b).State -eq 'none') 'B has no backup folder before it follows anything'
    Set-Role $b 2 0 "127.0.0.1:$portA"
    Assert-Rig (Wait-Until { (Get-Status $b) -like 'Connected to *Playlists mirrored: 6.*' } 30) "B follows A: '$(Get-Status $b)'"
    Assert-Rig (Close-UnisonPage $b) 'B: the page closes'
    $bFirst = Find-Backups $b 'before following'
    Assert-Rig ($bFirst.Count -eq 1) "B saved one backup when it started following ($($bFirst.Count))"
    if ($bFirst.Count -ge 1) {
        Assert-Rig ($bFirst[0].Files.Count -eq $bPre.Count) "B's backup holds all $($bPre.Count) of its playlists ($($bFirst[0].Files.Count) files)"
        Assert-BackupOf $bFirst[0] $bPre @($bPre | ForEach-Object { $_.Name }) 'B before following'
    }
    Show-Backups $b 'after it started following A'
    Note "B's console: $((Get-ConsoleLines $b 'backup') -join ' / ')"
    $a0 = Get-Snapshot $a
    $b0 = Get-Snapshot $b
    Show-Snapshot $a 'before any switch'
    Show-Snapshot $b 'before any switch'
    Assert-Rig ((Get-Backups $a).State -eq 'none') 'A, a leader, made no backup'

    Write-Rig '---- the leader A is switched to Follower: its search picks C by itself, Apply'
    Assert-Rig (Open-UnisonPage $a) 'A: the page opens'
    Assert-Rig (Set-PageChoice $a $idRole 2) 'A: Follower chosen'
    $picked = Wait-Until { (Get-PageChoice $a $idMain) -ge 1 } 8
    Assert-Rig $picked "A: the search picked a leader by itself ('$(Get-Status $a)')"
    Save-RigWindowShot $a 'Preferences' (Join-Path $Out '01-a-follower-chosen.png')
    Assert-Rig (Push-RigApply $a) 'A: Apply'
    Assert-Rig (Wait-Until { (Get-Status $a) -like 'Connected to *Waiting for your decision: 1.*' } 30) "A follows C: '$(Get-Status $a)'"
    Start-Sleep -Seconds 3
    Save-RigWindowShot $a 'Preferences' (Join-Path $Out '02-a-following-c.png')
    Assert-Rig (Close-UnisonPage $a) 'A: the page closes'
    Show-Snapshot $a 'after becoming a follower of C'
    $a1 = Assert-Kept $a $a0 'A as a follower of C' @('Empty here') (Get-Names $c)
    $filled = @($a1 | Where-Object { $_.Name -eq 'Empty here' })
    Note "A's empty 'Empty here' now has $($filled[0].Entries.Count) tracks from C (mirror: $($filled[0].Mirror))"
    $different = @($a1 | Where-Object { $_.Name -eq 'Different' })
    Assert-Rig ($different.Count -eq 1 -and -not $different[0].Mirror -and $different[0].Entries.Count -eq 2) "A's 'Different' is untouched and waits for a decision"
    Assert-Rig (@($a1 | Where-Object { $_.Name -eq 'Only on C' -and $_.Mirror }).Count -eq 1) 'C''s other playlist arrived on A'
    Assert-Rig (@($a1 | Where-Object { $_.Name -eq 'Smart' -and $_.Flags -match 'u' }).Count -eq 1) 'A''s autoplaylist is still an autoplaylist'
    Show-Backups $a 'after it started following C'
    $aFirst = Find-Backups $a 'before following'
    Assert-Rig ($aFirst.Count -eq 1) "A saved one backup of everything when it started following ($($aFirst.Count))"
    if ($aFirst.Count -ge 1) {
        Assert-Rig ($aFirst[0].Files.Count -eq $a0.Count) "A's backup holds all $($a0.Count) of its playlists ($($aFirst[0].Files.Count) files)"
        Assert-BackupOf $aFirst[0] $a0 @($a0 | ForEach-Object { $_.Name }) 'A before following'
    }
    $aTaken = Find-Backups $a 'before taking over playlists'
    Assert-Rig ($aTaken.Count -eq 1) "A saved one backup before taking over its own playlists ($($aTaken.Count))"
    if ($aTaken.Count -ge 1) {
        Assert-BackupOf $aTaken[0] $a0 @('Same', 'Empty here') 'A before taking over'
        Assert-Rig (@($aTaken[0].Files | Where-Object { $_.Name -in @('Rock', 'Jazz', 'Different', 'Smart') }).Count -eq 0) 'that backup holds only the playlists that were taken over'
        Assert-Rig ([string]::CompareOrdinal($aFirst[0].Name, $aTaken[0].Name) -le 0) "the backup of everything came first ('$($aFirst[0].Name)', '$($aTaken[0].Name)')"
    }
    Note "A's console: $((Get-ConsoleLines $a 'backup') -join ' / ')"
    Start-Sleep -Seconds 5
    Assert-Rig (Open-UnisonPage $b) 'B: the page opens'
    Note "B, whose leader stopped being one: '$(Get-Status $b)'"
    Assert-Rig (Close-UnisonPage $b) 'B: the page closes'
    [void](Assert-Kept $b $b0 'B after its leader became a follower')

    Write-Rig '---- A is switched to Off'
    Set-Role $a 0 0 ''
    Start-Sleep -Seconds 3
    Assert-Rig (Close-UnisonPage $a) 'A: the page closes'
    $a2 = Assert-Kept $a $a1 'A switched off' -SameTags

    Write-Rig '---- A is switched back to Leader'
    Set-Role $a 1 $portA ''
    Assert-Rig (Wait-Until { (Get-Status $a) -like "Listening on port $portA.*" } 20) "A listens again: '$(Get-Status $a)'"
    Assert-Rig (Close-UnisonPage $a) 'A: the page closes'
    Assert-Rig (Open-UnisonPage $b) 'B: the page opens'
    Assert-Rig (Wait-Until { (Get-Status $b) -like 'Connected to *' } 60) "B finds A again by itself: '$(Get-Status $b)'"
    Assert-Rig (Close-UnisonPage $b) 'B: the page closes'
    Start-Sleep -Seconds 5
    $a3 = Assert-Kept $a $a2 'A leader again' -SameTags
    $b3 = Assert-Kept $b $b0 'B after A came back as leader' @('Empty here') (Get-Names $a)
    Show-Snapshot $b 'after A came back as leader'
    Assert-Rig ((Find-Backups $b 'before following').Count -eq 1) 'B made no second backup of everything: it never stopped following A'

    Write-Rig '---- B is given an address where nothing listens, then the address of A again'
    Set-Role $b 2 0 '127.0.0.1:1'
    Start-Sleep -Seconds 5
    Note "B with an address where nothing listens: '$(Get-Status $b)'"
    Assert-Rig (Close-UnisonPage $b) 'B: the page closes'
    Assert-Rig ((Find-Backups $b 'before following').Count -eq 1) 'B made no backup for an address it never reached'
    Set-Role $b 2 0 "127.0.0.1:$portA"
    Assert-Rig (Wait-Until { (Get-Status $b) -like 'Connected to *' } 30) "B follows A again: '$(Get-Status $b)'"
    Assert-Rig (Close-UnisonPage $b) 'B: the page closes'
    Start-Sleep -Seconds 3
    Assert-Rig ((Find-Backups $b 'before following').Count -eq 1) 'B made no backup when it reached the leader it had followed before'

    Write-Rig '---- A follows C again; then C deletes all its playlists'
    Set-Role $a 2 0 "127.0.0.1:$portC"
    Assert-Rig (Wait-Until { (Get-Status $a) -like 'Connected to *' } 30) "A follows C again: '$(Get-Status $a)'"
    Assert-Rig (Close-UnisonPage $a) 'A: the page closes'
    Start-Sleep -Seconds 3
    $a4 = Assert-Kept $a $a3 'A following C again'
    $aSecond = Find-Backups $a 'before following'
    Assert-Rig ($aSecond.Count -eq 2) "A saved a second backup of everything when it became a follower again ($($aSecond.Count))"
    if ($aSecond.Count -ge 2) { Assert-BackupOf $aSecond[1] $a3 @($a3 | ForEach-Object { $_.Name }) 'A before following again' }
    foreach ($name in 'Only on C', 'Empty here', 'Different', 'Same') { [void](Remove-Playlist $c $name) }
    Start-Sleep -Seconds 8
    $a5 = Assert-Kept $a $a4 'C deleted everything; A holds the deletions back' -SameTags
    Assert-Rig (Open-UnisonPage $a) 'A: the page opens'
    Assert-Rig (Push-PageButton $a $idDecisions) 'A: Decisions'
    Assert-Rig (Wait-Until { (Get-WindowText $a $decisions $idDeleteText) -like 'The leader removed *' } 15) "A asks: '$(Get-WindowText $a $decisions $idDeleteText)'"
    Save-RigWindowShot $a $decisions (Join-Path $Out '03-a-asks-about-deletions.png')
    Assert-Rig (Close-UnisonPage $a) 'A: the page closes'
    Assert-Rig (Push-WindowButton $a $decisions $idDeleteNo) 'A: Keep them'
    Start-Sleep -Seconds 4
    $a6 = Assert-Kept $a $a5 'A kept them'
    $stillMirrors = @($a6 | Where-Object { $_.Mirror -and $_.Name -in @('Same', 'Empty here', 'Only on C') })
    Assert-Rig ($stillMirrors.Count -eq 0) "the three playlists C deleted are ordinary playlists on A now ($(($stillMirrors | ForEach-Object { $_.Name }) -join ', '))"
    $lost = (Compare-Kept $a0 $a6 @('Empty here')).Missing
    Assert-Rig ($lost.Count -eq 0) "after all of that A still has every playlist it started with ($($lost -join ', '))"
    Assert-Rig ((Find-Backups $a 'before deleting mirrors').Count -eq 0) 'keeping them saved no deletion backup'
    Show-Snapshot $a 'after keeping them'
    [void][RigWindows]::CloseWindow([uint32]$a.Process.Id, $decisions)

    Write-Rig '---- C adds two playlists and deletes one of them; A deletes its mirror after a backup, and the backup brings it back'
    [void](Add-Playlist $c 'Temp 1' (Tracks 'Temp 1' 3))
    [void](Add-Playlist $c 'Temp 2' (Tracks 'Temp 2' 2))
    Assert-Rig (Wait-Until { @((Get-Snapshot $a) | Where-Object { $_.Mirror -and $_.Name -in @('Temp 1', 'Temp 2') -and $_.Entries.Count -gt 0 }).Count -eq 2 } 30) 'A mirrors Temp 1 and Temp 2'
    $a7 = Get-Snapshot $a
    Show-Snapshot $a 'with Temp 1 and Temp 2'
    [void](Remove-Playlist $c 'Temp 1')
    Start-Sleep -Seconds 6
    Assert-Rig (@((Get-Snapshot $a) | Where-Object { $_.Name -eq 'Temp 1' }).Count -eq 1) 'A has not deleted Temp 1 by itself (one of its few mirrors)'
    Assert-Rig (Open-UnisonPage $a) 'A: the page opens'
    Assert-Rig (Push-PageButton $a $idDecisions) 'A: Decisions'
    Assert-Rig (Wait-Until { (Get-WindowText $a $decisions $idDeleteText) -like 'The leader removed 1 playlist: "Temp 1". Delete it here too?' } 15) "A asks: '$(Get-WindowText $a $decisions $idDeleteText)'"
    Assert-Rig (Close-UnisonPage $a) 'A: the page closes'
    Assert-Rig (Push-WindowButton $a $decisions $idDeleteYes) 'A: Delete it'
    Assert-Rig (Wait-Until { @((Get-Snapshot $a) | Where-Object { $_.Name -eq 'Temp 1' }).Count -eq 0 } 15) 'A deleted its mirror of Temp 1'
    [void][RigWindows]::CloseWindow([uint32]$a.Process.Id, $decisions)
    $aDeleted = Find-Backups $a 'before deleting mirrors'
    Assert-Rig ($aDeleted.Count -eq 1) "A saved one backup before deleting ($($aDeleted.Count))"
    if ($aDeleted.Count -ge 1) {
        Assert-Rig ($aDeleted[0].Files.Count -eq 1) "that backup holds only the deleted mirror ($(@($aDeleted[0].Files | ForEach-Object { $_.Name }) -join ', '))"
        Assert-BackupOf $aDeleted[0] $a7 @('Temp 1') 'A before deleting'
        $loaded = Invoke-Driver $a 'loadfile' @($aDeleted[0].Name, 'Temp 1', 'Temp 1 brought back')
        Note "loaded the backup file into a new playlist: $($loaded -join ' ')"
        $back = @((Get-Snapshot $a) | Where-Object { $_.Name -eq 'Temp 1 brought back' })
        $original = @($a7 | Where-Object { $_.Name -eq 'Temp 1' })
        Assert-Rig ($back.Count -eq 1 -and $original.Count -eq 1 -and (($back[0].Entries -join "`n") -ceq ($original[0].Entries -join "`n"))) "the backup file loads back as the same $($original[0].Entries.Count) tracks"
    }
    $a8 = Assert-Kept $a $a6 'A after the deletion' -arrivals @('Temp 2', 'Temp 1 brought back')

    Write-Rig '---- the Open backups button opens the folder in Explorer'
    Assert-Rig (Open-UnisonPage $a) 'A: the page opens'
    Save-RigWindowShot $a 'Preferences' (Join-Path $Out '04-a-page-with-open-backups.png')
    Assert-Rig (Push-PageButton $a $idBackups) 'A: Open backups'
    $opened = Wait-Until { [RigWindows]::FindAnyWindow('unison-backups') -ne [IntPtr]::Zero } 15
    Assert-Rig $opened 'an Explorer window on unison-backups opened'
    if ($opened) {
        Start-Sleep -Seconds 2
        Save-RigScreenshot (Join-Path $Out '05-explorer-on-backups.png')
        [void][RigWindows]::CloseAnyWindow('unison-backups')
        Assert-Rig (Wait-Until { [RigWindows]::FindAnyWindow('unison-backups') -eq [IntPtr]::Zero } 10) 'the Explorer window closed again'
    }
    Assert-Rig (Close-UnisonPage $a) 'A: the page closes'

    Write-Rig '---- each kind of backup keeps its newest 30, and the oldest "before following" besides; nothing else in the folder is touched'
    foreach ($second in 0..34) { [void](Invoke-Driver $a 'makefolder' @(('2020-01-01 00-00-{0:D2} before following' -f $second))) }
    [void](Invoke-Driver $a 'makefolder' @('2019-01-01 00-00-00 before following'))
    [void](Invoke-Driver $a 'makefolder' @('2019-12-31 23-59-59 before following', 'notes.txt'))
    [void](Invoke-Driver $a 'makefolder' @('my stuff', 'keep.txt'))
    [void](Invoke-Driver $a 'makefolder' @('2020-01-01 00-00-59 before following.writing'))
    $before = @((Get-Backups $a).Folders | ForEach-Object { $_.Name })
    $finishedBefore = @($before | Where-Object { $_ -match $stampPattern -and $_ -notlike '*.writing' })
    Note "A's backup folder before: $($before.Count) folders, $($finishedBefore.Count) of them backups"
    Set-Role $a 0 0 ''
    Start-Sleep -Seconds 2
    Assert-Rig (Close-UnisonPage $a) 'A: the page closes'
    Set-Role $a 2 0 "127.0.0.1:$portC"
    Assert-Rig (Wait-Until { (Get-Status $a) -like 'Connected to *' } 30) "A follows C once more: '$(Get-Status $a)'"
    Assert-Rig (Close-UnisonPage $a) 'A: the page closes'
    $after = Get-Backups $a
    $afterNames = @($after.Folders | ForEach-Object { $_.Name })
    $new = @($afterNames | Where-Object { $_ -notin $before })
    Assert-Rig ($new.Count -eq 1 -and $new[0] -like '* before following') "one new backup ($($new -join ', '))"
    $everyBackup = [string[]]@($finishedBefore + $new)
    [Array]::Sort($everyBackup, [StringComparer]::Ordinal)
    $expectedGone = @()
    foreach ($group in @($everyBackup | Group-Object -CaseSensitive { $(if ($_.Length -gt 20) { $_.Substring(20) } else { '' }) -replace ' \(\d+\)$', '' })) {
        $first = if ($group.Name -ceq 'before following') { 1 } else { 0 }
        $excess = $group.Count - $first - 30
        if ($excess -le 0) { continue }
        $expectedGone += @($group.Group | Select-Object -Skip $first | Where-Object { $_ -ne '2019-12-31 23-59-59 before following' -and $_ -ne $new[0] } | Select-Object -First $excess)
    }
    $expectedGone = [string[]]@($expectedGone)
    [Array]::Sort($expectedGone, [StringComparer]::Ordinal)
    $gone = [string[]]@($finishedBefore | Where-Object { $_ -notin $afterNames })
    [Array]::Sort($gone, [StringComparer]::Ordinal)
    Assert-Rig ($expectedGone.Count -gt 0 -and ($gone -join '|') -ceq ($expectedGone -join '|')) "the oldest backups of each kind beyond its newest 30 were removed ($($gone.Count) removed: $($gone[0]) ... $($gone[-1]); $($expectedGone.Count) expected)"
    Assert-Rig ($afterNames -ccontains '2019-01-01 00-00-00 before following') 'the oldest "before following" backup is kept'
    $notes = @($after.Folders | Where-Object { $_.Name -eq '2019-12-31 23-59-59 before following' })
    Assert-Rig ($notes.Count -eq 1 -and $notes[0].Others -contains 'notes.txt') 'an old backup folder holding a file of the user''s own is left with that file'
    $mine = @($after.Folders | Where-Object { $_.Name -eq 'my stuff' })
    Assert-Rig ($mine.Count -eq 1 -and $mine[0].Others -contains 'keep.txt') 'a folder of the user''s own is untouched'
    Assert-Rig (@($afterNames | Where-Object { $_ -like '*.writing' }).Count -eq 0) 'a backup left half written by a crash was removed'
    Assert-Rig (@($afterNames | Where-Object { $_ -like '2026-*' -or $_ -like '2027-*' }).Count -eq @(($finishedBefore + $new) | Where-Object { $_ -like '2026-*' -or $_ -like '2027-*' }).Count) 'every backup of this run is still there'
    Show-Backups $a 'after the newest backup'

    Write-Rig '---- B, a follower, becomes a leader; C, a leader whose backup cannot be saved, follows B'
    $b4 = Get-Snapshot $b
    Set-Role $b 1 $portB ''
    Assert-Rig (Wait-Until { (Get-Status $b) -like "Listening on port $portB.*" } 20) "B listens: '$(Get-Status $b)'"
    Assert-Rig (Close-UnisonPage $b) 'B: the page closes'
    [void](Assert-Kept $b $b4 'B as a leader' -SameTags)
    Assert-Rig ((Invoke-Driver $c 'blockbackups' @('on'))[0] -eq 'blocked') 'a file named unison-backups is in the way of C''s backups'
    $c0 = Get-Snapshot $c
    Show-Snapshot $c 'before following B'
    Set-Role $c 2 0 "127.0.0.1:$portB"
    $blocked = Wait-Until { (Get-Status $c) -like '*backup of this PC*could not be saved*' } 20
    Assert-Rig $blocked "C says it cannot save its backup: '$(Get-Status $c)'"
    Save-RigWindowShot $c 'Preferences' (Join-Path $Out '06-c-backup-cannot-be-saved.png')
    Assert-Rig (Close-UnisonPage $c) 'C: the page closes'
    Start-Sleep -Seconds 8
    $c1 = Get-Snapshot $c
    $cEmpty = @($c0 | Where-Object { $_.Entries.Count -eq 0 } | ForEach-Object { $_.Name })
    [void](Assert-Kept $c $c0 'C while its backup cannot be saved' -SameTags)
    Assert-Rig ($c1.Count -eq $c0.Count -and @($c1 | Where-Object { $_.Mirror }).Count -eq 0) "C created and took over nothing ($($c1.Count) playlists, $(@($c1 | Where-Object { $_.Mirror }).Count) mirrors)"
    Note "C's console: $((Get-ConsoleLines $c 'backup') -join ' / ')"
    Assert-Rig ((Invoke-Driver $c 'blockbackups' @('off'))[0] -eq 'free') 'the file is taken away'
    Assert-Rig (Open-UnisonPage $c) 'C: the page opens'
    $synced = Wait-Until { (Get-Status $c) -like 'Connected to *' -and (Get-Status $c) -notlike '*could not be saved*' } 60
    Assert-Rig $synced "C tries again by itself and follows B: '$(Get-Status $c)'"
    Assert-Rig (Close-UnisonPage $c) 'C: the page closes'
    Start-Sleep -Seconds 5
    $cFirst = Find-Backups $c 'before following'
    Assert-Rig ($cFirst.Count -eq 1) "C saved its backup on the next try ($($cFirst.Count))"
    if ($cFirst.Count -ge 1) { Assert-BackupOf $cFirst[0] $c0 @($c0 | ForEach-Object { $_.Name }) 'C before following' }
    $c2 = Assert-Kept $c $c0 'C following B' $cEmpty (Get-Names $b)
    Assert-Rig (@($c2 | Where-Object { $_.Mirror -and $_.Name -eq 'B own' }).Count -eq 1) 'B''s playlists arrived on C'
    Show-Snapshot $c 'following B'
    Show-Backups $c 'following B'

    Write-Rig '---- rapid role changes on A'
    $before = Get-Snapshot $a
    $rapid = @(2, 1, 0, 2, 0, 1, 2, 1, 0)
    $applied = 0
    foreach ($role in $rapid) {
        Assert-Rig (Open-UnisonPage $a) 'A: the page opens'
        $address = if ($role -eq 2) { "127.0.0.1:$portB" } else { '' }
        $done = Set-PageChoice $a $idRole $role
        if ($role -eq 1) { $done = (Set-PageText $a $idPort "$portA") -and $done }
        if ($role -eq 2) { $done = (Set-PageChoice $a $idMain 0) -and (Set-PageText $a $idAddress $address) -and $done }
        if ($done -and (Push-RigApply $a)) { $applied++ }
    }
    Assert-Rig ($applied -eq $rapid.Count) "A: each of the $($rapid.Count) role changes was entered and applied ($applied applied)"
    Start-Sleep -Seconds 5
    Assert-Rig (Close-UnisonPage $a) 'A: the page closes'
    Assert-Rig (Open-UnisonPage $a) 'A: the page opens again'
    $finalRole = Get-PageChoice $a $idRole
    $finalStatus = Get-Status $a
    Assert-Rig ($finalRole -eq 0 -and $finalStatus -like 'Off.*') "A: the last change, Off, is the role in effect (role choice $finalRole, '$finalStatus')"
    Assert-Rig (Close-UnisonPage $a) 'A: the page closes'
    [void](Assert-Kept $a $before 'A after nine role changes in a row' @($before | Where-Object { $_.Entries.Count -eq 0 } | ForEach-Object { $_.Name }) (Get-Names $b))
    Show-Backups $a 'at the end'
    $broken = @((Get-Backups $a).Folders | Where-Object { $_.Name -match $stampPattern } | ForEach-Object { $_.Files } | Where-Object { $_.Problem -ne '-' })
    Assert-Rig ($broken.Count -eq 0) "every backup file on A reads back ($($broken.Count) do not)"

    foreach ($rig in $all) {
        $stopped = Stop-Rig $rig
        Assert-Rig $stopped.Clean "$($rig.Name) closes cleanly ($($stopped.Milliseconds) ms, exit code $($stopped.ExitCode))"
        Assert-Rig ((Get-RigCrashReports $rig).Count -eq 0) "$($rig.Name): no crash report"
    }
} catch {
    Assert-Rig $false "roles stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'roles-stopped.png')
} finally {
    [void][RigWindows]::CloseAnyWindow('unison-backups')
    foreach ($rig in $all) { Stop-RigHard $rig }
    Complete-RigRun $Out
}

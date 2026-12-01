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
$cache = Join-Path $root 'cache'
$bin = Join-Path $root 'build\bin'
$port = 48131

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

function Tracks([string]$folder, [int[]]$numbers) {
    return @($numbers | ForEach-Object { "file://D:\Music\$folder\{0:D2}.flac" -f $_ })
}

function Add-Playlist($rig, [string]$name, [string[]]$paths) {
    $index = (Invoke-Driver $rig 'create' @($name))[0]
    if ($paths.Count -gt 0) { [void](Invoke-Driver $rig 'additems' (@($index, 'end') + ($paths | ForEach-Object { "0`t$_" }))) }
    return $index
}

function Get-Snapshot($rig) {
    $lists = New-Object System.Collections.Generic.List[object]
    $current = $null
    foreach ($line in (Invoke-Driver $rig 'dump' @($mirrorProperty) 60)) {
        if ($line.StartsWith("P`t")) {
            $parts = $line -split "`t"
            $current = [pscustomobject]@{ Index = [int]$parts[1]; Name = $parts[2]; Mirror = $false; Paths = New-Object System.Collections.Generic.List[string] }
            $lists.Add($current)
        } elseif ($line.StartsWith("X`t") -and $current) {
            $current.Mirror = $true
        } elseif ($line.StartsWith("E`t") -and $current) {
            $current.Paths.Add((($line -split "`t", 3)[2] -replace '\\\\', '\'))
        }
    }
    return ,$lists.ToArray()
}

function Get-List($rig, [string]$name) {
    $found = @((Get-Snapshot $rig) | Where-Object { $_.Name -ceq $name -and $_.Mirror })
    if ($found.Count -eq 0) { return $null }
    return $found[0]
}

function Short($paths) {
    return (@($paths | ForEach-Object { ($_ -split '\\')[-2] + ' ' + [IO.Path]::GetFileNameWithoutExtension($_) }) -join ', ')
}

function Assert-List($rig, [string]$name, [string[]]$expected, [string]$what, [double]$timeout = 20) {
    $same = Wait-Until { $list = Get-List $rig $name; $list -and (($list.Paths -join '|') -ceq ($expected -join '|')) } $timeout
    $list = Get-List $rig $name
    $seen = if ($list) { Short $list.Paths } else { 'no mirror' }
    Assert-Rig $same "$($rig.Name): $what ($seen)"
}

function Get-OwnDifference($rig) {
    $lists = Get-Snapshot $rig
    $mirrorNames = [string[]]@($lists | Where-Object { $_.Mirror } | ForEach-Object { $_.Name })
    return (Compare-RigLists $rig.Own @($lists | Where-Object { -not $_.Mirror }) -MayBeGone $mirrorNames)
}

function Find-Index($rig, [string]$name) {
    $found = @((Get-Snapshot $rig) | Where-Object { $_.Name -ceq $name -and ($_.Mirror -or $rig.Name -like '*leader*') })
    if ($found.Count -eq 0) { throw "no playlist $name on $($rig.Name)" }
    return $found[0].Index
}

$all = @()
try {
    $leader = New-Instance 'adopted-leader-2.26.3-x64' 'foobar2000-x64_v2.26.3.exe' 'x64'
    $one = New-Instance 'adopted-follower-1.6.20' 'foobar2000_v1.6.20.exe' 'Win32'
    $two = New-Instance 'adopted-follower-2.26.3-x86' 'foobar2000_v2.26.3.exe' 'Win32'
    $all = @($leader, $one, $two)
    $followers = @($one, $two)

    [void](Add-Playlist $leader 'Same' (Tracks 'Same' (1..5)))
    [void](Add-Playlist $leader 'Moved' (Tracks 'Moved' (1..3)))
    [void](Add-Playlist $leader 'Twice' (Tracks 'Twice' 1, 2, 1))
    foreach ($follower in $followers) { [void](Add-Playlist $follower 'Same' (Tracks 'Same' (1..5))) }

    Assert-Rig (Open-UnisonPage $leader) 'leader: the page opens'
    Assert-Rig ((Set-PageChoice $leader $idRole 1) -and (Set-PageText $leader $idPort "$port") -and (Push-RigApply $leader)) 'leader: Leader applied'
    Assert-Rig (Wait-Until { (Get-PageText $leader $idStatus) -like "Listening on port $port.*" } 20) "leader listens: '$(Get-PageText $leader $idStatus)'"
    Assert-Rig (Close-UnisonPage $leader) "$($leader.Name): the page closes"
    foreach ($follower in $followers) {
        $follower | Add-Member -NotePropertyName Own -NotePropertyValue (Get-Snapshot $follower) -Force
        Assert-Rig (Open-UnisonPage $follower) "$($follower.Name): the page opens"
        $done = Set-PageChoice $follower $idRole 2
        Start-Sleep -Seconds 3
        $done = (Set-PageChoice $follower $idMain 0) -and (Set-PageText $follower $idAddress "127.0.0.1:$port") -and $done
        Assert-Rig ($done -and (Push-RigApply $follower)) "$($follower.Name): Follower applied"
        Assert-Rig (Wait-Until { (Get-PageText $follower $idStatus) -like 'Connected to *' } 30) "$($follower.Name) follows: '$(Get-PageText $follower $idStatus)'"
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
        Assert-List $follower 'Same' (Tracks 'Same' (1..5)) 'its own identical Same was taken over as the mirror'
        Assert-List $follower 'Moved' (Tracks 'Moved' (1..3)) 'Moved arrived'
        Assert-List $follower 'Twice' (Tracks 'Twice' 1, 2, 1) 'Twice arrived'
    }

    Write-Rig '---- a track removed from a playlist that was taken over as a mirror, without a reconnect in between'
    foreach ($follower in $followers) { [void](Invoke-Driver $follower 'removeitems' @("$(Find-Index $follower 'Same')", '1', '1')) }
    Start-Sleep -Seconds 4
    foreach ($follower in $followers) {
        $copies = Get-OwnDifference $follower
        Write-Rig "note: $($follower.Name): playlists beside the mirrors after removing a track from the taken-over Same, against its own before following: $(if ($copies) { $copies } else { 'as before' })"
        Assert-Rig ($copies -eq '') "$($follower.Name): removing a track from a taken-over mirror is kept without a local copy, as the option says, and no other playlist appeared$(if ($copies) { ' - ' + $copies })"
    }

    Write-Rig '---- a track removed, then put back at the end (a move in two steps)'
    foreach ($follower in $followers) { [void](Invoke-Driver $follower 'removeitems' @("$(Find-Index $follower 'Moved')", '1', '1')) }
    Start-Sleep -Seconds 3
    foreach ($follower in $followers) { [void](Invoke-Driver $follower 'additems' @("$(Find-Index $follower 'Moved')", 'end', "0`t$(@(Tracks 'Moved' 2)[0])")) }
    Start-Sleep -Seconds 3
    foreach ($follower in $followers) { Assert-List $follower 'Moved' (Tracks 'Moved' 1, 3, 2) 'Moved shows my order' }
    [void](Invoke-Driver $leader 'additems' @("$(Find-Index $leader 'Moved')", 'end', "0`t$(@(Tracks 'Moved' 4)[0])"))
    foreach ($follower in $followers) {
        $kept = Wait-Until { $list = Get-List $follower 'Moved'; $list -and $list.Paths.Count -eq 4 } 20
        $list = Get-List $follower 'Moved'
        $order = if ($list) { Short $list.Paths } else { 'no mirror' }
        Write-Rig "note: $($follower.Name): Moved after the leader added track 4: $order"
        $wanted = @(((Tracks 'Moved' 1, 3, 2, 4) -join '|'), ((Tracks 'Moved' 1, 3, 4, 2) -join '|'))
        Assert-Rig ($kept -and $list -and ($wanted -contains ($list.Paths -join '|'))) "$($follower.Name): my move of track 2 to the end survives the leader's next change ($order)"
    }

    Write-Rig '---- the later of two equal tracks removed'
    foreach ($follower in $followers) { [void](Invoke-Driver $follower 'removeitems' @("$(Find-Index $follower 'Twice')", '2', '1')) }
    Start-Sleep -Seconds 3
    foreach ($follower in $followers) { Assert-List $follower 'Twice' (Tracks 'Twice' 1, 2) 'Twice shows my removal' }
    [void](Invoke-Driver $leader 'additems' @("$(Find-Index $leader 'Twice')", 'end', "0`t$(@(Tracks 'Twice' 3)[0])"))
    foreach ($follower in $followers) {
        $list = $null
        $arrived = Wait-Until { $list = Get-List $follower 'Twice'; $list -and $list.Paths.Count -eq 3 } 20
        $list = Get-List $follower 'Twice'
        $order = if ($list) { Short $list.Paths } else { 'no mirror' }
        Write-Rig "note: $($follower.Name): Twice after the leader added track 3: $order"
        Assert-Rig ($arrived -and $list -and (($list.Paths -join '|') -ceq ((Tracks 'Twice' 1, 2, 3) -join '|'))) "$($follower.Name): the leader's track 3 arrived and the first copy of track 1 stays first ($order)"
    }
    foreach ($follower in $followers) {
        $copies = Get-OwnDifference $follower
        Assert-Rig ($copies -eq '') "$($follower.Name): after all the kept edits, besides the mirrors there are only its own playlists$(if ($copies) { ' - ' + $copies })"
    }

    foreach ($rig in $all) {
        $stopped = Stop-Rig $rig
        Assert-Rig $stopped.Clean "$($rig.Name) closes cleanly ($($stopped.Milliseconds) ms, exit code $($stopped.ExitCode))"
        Assert-Rig ((Get-RigCrashReports $rig).Count -eq 0) "$($rig.Name): no crash report"
    }
} catch {
    Assert-Rig $false "adopted stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'adopted-stopped.png')
} finally {
    foreach ($rig in $all) { Stop-RigHard $rig }
    Complete-RigRun $Out
}

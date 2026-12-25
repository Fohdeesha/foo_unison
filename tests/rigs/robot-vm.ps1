#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [Parameter(Mandatory = $true)][ValidateSet('leader', 'follower')][string]$Phase,
    [string]$RobotAddress = '192.168.1.90',
    [int]$Port = 47816,
    [string]$ClashFile = '',
    [int]$Seconds = 600
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out -PortName 'robot' -Peers @($RobotAddress)

$ClashName = if ($ClashFile) { ([IO.File]::ReadAllLines($ClashFile, [Text.Encoding]::UTF8))[0] } else { '' }

function Compare-Mirrors($rig, $shared) {
    return (Compare-RigLists $shared @((Get-Lists $rig) | Where-Object { $_.Mirror }))
}

$all = @()
try {
    if ($Phase -eq 'leader') {
        $followers = @(
            (New-Instance 'robot-follower-1.6.20' '1.6.20'),
            (New-Instance 'robot-follower-2.26.3-x64' '2.26.3-x64'),
            (New-Instance 'robot-follower-2.26.3-x86' '2.26.3-x86')
        )
        $all = $followers
        $truth = $null
        Assert-Rig (Wait-RigUntil { $script:truth = Get-SharedLists $RobotAddress $Port; $null -ne $script:truth } 300) "the leader on $RobotAddress answers a fetch of every playlist"
        $entries = 0
        foreach ($list in $truth) { $entries += $list.Paths.Count }
        Note "the leader shares $($truth.Count) playlists with $entries entries"
        Add-KnownLeader $Port 'Robot leader'
        $started = Get-Date
        foreach ($follower in $followers) {
            Assert-Rig (Open-UnisonPage $follower) "$($follower.Name): the page opens"
            $done = Set-PageChoice $follower $idRole $roleFollower
            $label = Select-RigLeader $follower 'Robot leader' 15
            Note "$($follower.Name): the search found the leader of this test: $label"
            Assert-Rig ($done -and (Push-RigApply $follower)) "$($follower.Name): Follower applied"
            Assert-Follows $follower "${RobotAddress}:$Port" 60
            Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
        }
        foreach ($follower in $followers) {
            $script:difference = 'never compared'
            $same = Wait-RigUntil { $script:difference = Compare-Mirrors $follower $truth; $script:difference -eq '' } 300
            Note "$($follower.Name): first sync done $([int]((Get-Date) - $started).TotalSeconds) s after the first Apply"
            Assert-Rig $same "$($follower.Name): every playlist of the leader is mirrored exactly$(Show-Difference $script:difference)"
        }
        $events = @{}
        $deadline = (Get-Date).AddSeconds(240)
        while ((Get-Date) -lt $deadline) {
            foreach ($follower in $followers) {
                $test = @((Get-Heads $follower) | Where-Object { $_.Mirror -and $_.Name -like 'Unison test*' })
                $state = if ($test.Count -eq 0) { 'none' } else { "$($test[0].Name) $($test[0].Count)" }
                $key = "$($follower.Name) $state"
                if (-not $events.ContainsKey($key)) {
                    $events[$key] = Get-Date
                    Note "$($follower.Name): Unison test is now '$state' at $(Get-Date -Format 'HH:mm:ss')"
                }
            }
            Start-Sleep -Seconds 1
        }
        foreach ($follower in $followers) {
            foreach ($state in @('Unison test 3', 'Unison test 4', 'Unison test renamed 4')) {
                Assert-Rig ($events.ContainsKey("$($follower.Name) $state")) "$($follower.Name): saw '$state'"
            }
            $lists = Get-Lists $follower
            Assert-Rig (@($lists | Where-Object { $_.Name -like 'Unison test*' }).Count -eq 0) "$($follower.Name): the deleted test playlist is gone"
            $beside = @($lists | Where-Object { -not $_.Mirror -and $ignored -notcontains $_.Name.ToLowerInvariant() -and $_.Name -cne 'Default' -and $_.Name -cne 'Default Playlist' })
            Assert-Rig ($beside.Count -eq 0) "$($follower.Name): no playlist beside the mirrors and the install's own default playlist ($(@($beside | ForEach-Object { "'$($_.Name)' $($_.Count) tracks" }) -join ', '))"
            $difference = Compare-Mirrors $follower $truth
            Assert-Rig ($difference -eq '') "$($follower.Name): still exactly the leader's playlists$(Show-Difference $difference)"
        }
    } else {
        $leader = New-Instance 'robot-leader-1.6.20' '1.6.20'
        $all = @($leader)
        foreach ($set in @(@('Unison A', 'A', 10), @('Unison B', 'B', 5), @('Unison C', 'C', 3), @($ClashName, 'Clash', 2))) {
            [void](Add-Playlist $leader $set[0] @(1..$set[2] | ForEach-Object { "file://D:\Music\Unison $($set[1])\{0:D2}.flac" -f $_ }))
        }
        Set-Leader $leader $Port 'Robot test leader'
        Assert-Rig (Open-UnisonPage $leader) 'leader: the page opens again'
        Assert-Rig (Wait-Status $leader ($say.Followers -f 1) 300) "robot-pc connected: '$(Get-Status $leader)'"
        Assert-Rig (Close-UnisonPage $leader) 'leader: the page closes'
        Start-Sleep -Seconds 60
        Add-Items $leader (Find-Index $leader 'Unison A') @('file://D:\Music\Unison A\11.flac')
        Note 'appended track 11 to Unison A'
        Start-Sleep -Seconds 20
        [void](Invoke-Driver $leader 'remove' @("$(Find-Index $leader 'Unison B')"))
        Note 'deleted Unison B'
        $deadline = (Get-Date).AddSeconds($Seconds)
        Assert-Rig (Open-UnisonPage $leader) 'leader: the page opens again'
        $gone = $false
        $back = $false
        while ((Get-Date) -lt $deadline) {
            $status = Get-Status $leader
            if (-not $gone -and $status -like ($say.Followers -f 0)) { $gone = $true; Note "robot-pc left at $(Get-Date -Format 'HH:mm:ss')" }
            if ($gone -and -not $back -and $status -like ($say.Followers -f 1)) { $back = $true; Note "robot-pc came back at $(Get-Date -Format 'HH:mm:ss')" }
            if ($back -and $status -like ($say.Followers -f 0)) { Note "robot-pc left again at $(Get-Date -Format 'HH:mm:ss')"; break }
            Start-Sleep -Seconds 2
        }
        Assert-Rig ($gone -and $back) 'robot-pc left for its restart and came back'
        Assert-Rig (Close-UnisonPage $leader) 'leader: the page closes'
    }
    Close-Rigs $all
} catch {
    Assert-Rig $false "robot-vm stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'robot-vm-stopped.png')
} finally {
    Complete-RigRun $Out
}

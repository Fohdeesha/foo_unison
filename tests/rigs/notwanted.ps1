#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$port = 48171
$spaced = ' Spaced '

function Track([string]$name, [int]$number) {
    return "file://D:\Music\NotWanted\$($name.Trim())\{0:D2}.flac" -f $number
}

function Assert-Gone($follower, [string]$name, [string]$what) {
    Assert-Rig (-not (Test-List $follower $name)) "$($follower.Name): '$name', deleted while Off$what, stays gone"
    $said = Get-ConsoleLines $follower $say.LogGoneWhileAway
    Assert-Rig ($said.Count -eq 1) "$($follower.Name): the console says so once ($($said -join ' / '))"
    Open-Decisions $follower
    $listed = Get-SkippedNames $follower
    Assert-Rig ($listed -ccontains $name) "$($follower.Name): '$name' is listed under Decisions as not mirrored here ($(@($listed | ForEach-Object { "'$_'" }) -join ', '))"
    Assert-Rig (Close-Decisions $follower) "$($follower.Name): the decisions window closes"
}

function Set-FollowerAgain($follower) {
    Assert-Rig (Open-UnisonPage $follower) "$($follower.Name): the page opens"
    [void](Get-ConsoleLines $follower -Clear)
    $chosen = Set-PageChoice $follower $idRole $roleFollower
    Start-Sleep -Seconds 3
    Assert-Rig ($chosen -and (Push-RigApply $follower)) "$($follower.Name): Follower applied again, with the leader the page still knows"
    Assert-Follows $follower "127.0.0.1:$port"
    Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
    Start-Sleep -Seconds 4
}

try {
    $leader = New-Instance 'notwanted-leader-2.26.3-x64' '2.26.3-x64'
    $one = New-Instance 'notwanted-follower-1.6.20' '1.6.20'
    $two = New-Instance 'notwanted-follower-2.26.3-x86' '2.26.3-x86'
    $followers = @($one, $two)
    $names = @($spaced, 'Plain', 'While off', 'While off, restarted', 'While off, typed', 'Stays 1', 'Stays 2')

    foreach ($name in $names) { [void](Add-Playlist $leader $name @(Track $name 1)) }
    Set-Leader $leader $port
    foreach ($follower in $followers) {
        Set-Follower $follower $port
        Assert-Rig (Wait-RigUntil { @($names | Where-Object { -not (Test-List $follower $_ 'mirror') }).Count -eq 0 } 20) "$($follower.Name): all $($names.Count) mirrors arrived, the name with outer spaces exactly"
    }

    Write-Rig '---- each follower deletes the mirror whose name has outer spaces, and is closed and started again'
    foreach ($follower in $followers) {
        $mirror = Find-Lists $follower $spaced
        Assert-Rig ($mirror.Count -eq 1 -and $mirror[0].Mirror) "$($follower.Name): the spaced mirror carries its tag"
        [void](Invoke-Driver $follower 'remove' @("$($mirror[0].Index)"))
    }
    Start-Sleep -Seconds 3
    foreach ($follower in $followers) {
        $stopped = Stop-Rig $follower
        Assert-Rig $stopped.Clean "$($follower.Name) closes cleanly"
        Assert-Rig ((Start-Rig $follower) -ge 0) "$($follower.Name) started again"
    }
    foreach ($follower in $followers) { Wait-Follows $follower }
    Start-Sleep -Seconds 4
    foreach ($follower in $followers) { Assert-Rig (-not (Test-List $follower $spaced)) "$($follower.Name): the deleted mirror stayed gone after the restart" }

    Write-Rig '---- the leader loses that playlist''s id and gives it a new one'
    $source = Find-Lists $leader $spaced
    Assert-Rig ($source.Count -eq 1 -and $source[0].LeaderId -ne '') 'leader: the spaced playlist has an id'
    $oldId = $source[0].LeaderId
    [void](Invoke-Driver $leader 'removeprop' @("$($source[0].Index)", $leaderIdProperty))
    Add-Items $leader $source[0].Index @(Track $spaced 2)
    Assert-Rig (Wait-RigUntil { $list = Get-List $leader $spaced; $list -and $list.LeaderId -ne '' -and $list.LeaderId -ne $oldId } 20) 'leader: the spaced playlist got a new id'
    Add-Items $leader (Find-Index $leader 'Plain') @(Track 'Plain' 2)
    foreach ($follower in $followers) {
        Assert-List $follower 'Plain' @((Track 'Plain' 1), (Track 'Plain' 2)) 'Plain is still in step with the leader' 30
        Start-Sleep -Seconds 2
        Assert-Rig (-not (Test-List $follower $spaced)) "$($follower.Name): the deleted mirror stays gone under its new id (its name, outer spaces included, still pairs it)"
    }

    Write-Rig '---- Off, a mirror deleted, Follower again'
    foreach ($follower in $followers) {
        Set-RoleOff $follower
        [void](Invoke-Driver $follower 'remove' @("$(Find-Index $follower 'While off' 'mirror')"))
        Set-FollowerAgain $follower
        Assert-Gone $follower 'While off' ''
    }

    Write-Rig '---- Off, a mirror deleted, foobar2000 closed and started, Follower again'
    foreach ($follower in $followers) {
        Set-RoleOff $follower
        [void](Invoke-Driver $follower 'remove' @("$(Find-Index $follower 'While off, restarted' 'mirror')"))
        $stopped = Stop-Rig $follower
        Assert-Rig $stopped.Clean "$($follower.Name) closes cleanly while Off"
        Assert-Rig ((Start-Rig $follower) -ge 0) "$($follower.Name) started again, still Off"
        Set-FollowerAgain $follower
        Assert-Gone $follower 'While off, restarted' ' before a restart'
        Assert-Rig (-not (Test-List $follower 'While off')) "$($follower.Name): 'While off' is still gone as well"
        Assert-Rig ((Test-List $follower 'Stays 1' 'mirror') -and (Test-List $follower 'Stays 2' 'mirror')) "$($follower.Name): the mirrors that were not deleted are still there"
    }

    Write-Rig '---- Off, a mirror deleted, Follower again with the address typed and nothing picked from the list'
    foreach ($follower in $followers) {
        Set-RoleOff $follower
        [void](Invoke-Driver $follower 'remove' @("$(Find-Index $follower 'While off, typed' 'mirror')"))
        [void](Get-ConsoleLines $follower -Clear)
        Set-Follower $follower $port
        Start-Sleep -Seconds 4
        Assert-Gone $follower 'While off, typed' ' and before the address was typed'
    }

    Close-Rigs @($leader, $one, $two)
} catch {
    Assert-Rig $false "notwanted stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'notwanted-stopped.png')
} finally {
    Complete-RigRun $Out
}

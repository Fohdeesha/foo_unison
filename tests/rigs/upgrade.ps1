#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$port = 48251

function New-Upgraded([string]$name, [string]$build, [string]$profileFrom) {
    $rig = New-Rig $name $build
    Add-Unison $rig
    New-Item -ItemType Directory -Force $rig.Profile | Out-Null
    Copy-Item (Join-Path $profileFrom '*') $rig.Profile -Recurse -Force
    Remove-Item (Join-Path $rig.Profile 'running') -Force -ErrorAction SilentlyContinue
    Remove-Item (Join-Path $rig.Profile 'unison-testdriver') -Recurse -Force -ErrorAction SilentlyContinue
    $rig.Ported = $true
    Assert-Rig ((Start-Rig $rig 90) -ge 0) "$name started, with the discovery port of the profile it took up"
    [void](Close-RigFirstRunDialog $rig)
    return $rig
}

function Numbered([string]$name, [int]$count) {
    return @(0..($count - 1) | ForEach-Object { "file://D:\Music\Upgrade\$name\$_.flac" })
}

function Show-Console($rig, [string]$what) {
    $lines = Get-ConsoleLines $rig -Clear
    foreach ($line in $lines) { Note "${what}: $($rig.Name): $line" }
    return ,$lines
}

function Get-Holders($rig, [string]$path) {
    return ,@((Get-Lists $rig) | Where-Object { $_.Paths -ccontains $path })
}

try {
    Write-Rig '---- a 1.6.20 follower whose profile is taken up by 2.26.3 x86 and by 2.26.3 x64'
    $leader = New-Instance 'up-leader-2x64' '2.26.3-x64'
    foreach ($name in 'Alpha', 'Beta', 'Gamma', 'Delta') { [void](Add-Playlist $leader $name (Numbered $name 8)) }
    Set-Leader $leader $port
    $old = New-Instance 'up-follower-1.6.20' '1.6.20' -TimeoutSeconds 90
    Set-Follower $old $port -Quick
    Assert-Rig (Wait-RigUntil { (Get-MirrorDifference $leader $old) -eq '' } 60) "$($old.Name) mirrors the leader"
    $mine = 'file://D:\Music\Upgrade\mine.flac'
    Add-Items $old (Find-Index $old 'Alpha' 'mirror') @($mine) '2'
    [void](Invoke-Driver $old 'remove' @("$(Find-Index $old 'Delta' 'mirror')"))
    Start-Sleep -Seconds 4
    $held = Get-Holders $old $mine
    Assert-Rig ($held.Count -eq 1 -and $held[0].Mirror -and (Get-LocalCopies $old).Count -eq 0 -and -not (Test-List $old 'Delta')) "$($old.Name): the added track is kept in the mirror and the deleted mirror is gone"
    [void](Show-Console $old 'before the upgrade')
    $stopped = Stop-Rig $old
    Assert-Rig $stopped.Clean "$($old.Name) closed cleanly"

    $x86 = $null
    $upgraded = @()
    foreach ($target in @(@{ name = 'up-follower-2x86'; build = '2.26.3-x86'; from = 'old' }, @{ name = 'up-follower-2x64'; build = '2.26.3-x64'; from = 'old' }, @{ name = 'up-follower-x86-to-x64'; build = '2.26.3-x64'; from = 'x86' })) {
        $source = if ($target.from -eq 'x86') { $x86.Profile } else { $old.Profile }
        $new = New-Upgraded $target.name $target.build $source
        $upgraded += $new
        if ($target.name -eq 'up-follower-2x86') { $x86 = $new }
        $lists = Get-Lists $new
        Note "$($new.Name) after taking up the 1.6.20 profile: $(@($lists | ForEach-Object { "$($_.Name)$(if ($_.Mirror) { ' [mirror]' }) $($_.Paths.Count)" }) -join ', ')"
        Assert-Rig (@($lists | Where-Object { $_.Mirror }).Count -ge 3) "$($new.Name): the mirror tags came through the upgrade ($(@($lists | Where-Object { $_.Mirror }).Count) tagged)"
        $connected = Wait-RigUntil { (Read-Status $new) -like $say.Connected } 45
        Assert-Rig $connected "$($new.Name) follows the same leader without being set up again: '$(Read-Status $new)'"
        Start-Sleep -Seconds 6
        Assert-Rig (Wait-RigUntil { (Get-MirrorDifference $leader $new @('Delta') $mine) -eq '' } 60) "$($new.Name) is in step, the mirror deleted before the upgrade stays gone ($(Get-MirrorDifference $leader $new @('Delta') $mine))"
        $held = Get-Holders $new $mine
        Assert-Rig ($held.Count -eq 1 -and $held[0].Mirror) "$($new.Name): the track added before the upgrade is still in its mirror"
        Assert-Rig (-not (Test-List $new 'Delta')) "$($new.Name): 'Delta' is not there"
        Assert-Rig ((Get-LocalCopies $new).Count -eq 0) "$($new.Name): no local copy was made"
        $console = Show-Console $new 'after the upgrade'
        Assert-Rig (@($console | Where-Object { $_ -like "*$($reason.Following)*" }).Count -eq 0) "$($new.Name): no second backup before following"
        $stopped = Stop-Rig $new
        Assert-Rig $stopped.Clean "$($new.Name) closed cleanly"
    }
    $stopped = Stop-Rig $leader
    Assert-Rig $stopped.Clean "$($leader.Name) closed cleanly"

    Write-Rig '---- a 1.6.20 leader whose profile is taken up by 2.26.3 x86'
    $oldLeader = New-Instance 'up-leader-1.6.20' '1.6.20' -TimeoutSeconds 90
    foreach ($name in 'One', 'Two', 'Three', 'Four', 'Five', 'Six') { [void](Add-Playlist $oldLeader $name (Numbered $name 6)) }
    Set-Leader $oldLeader $port
    $follower = New-Instance 'up-follower-of-old' '2.26.3-x64'
    Set-Follower $follower $port -Quick
    Assert-Rig (Wait-RigUntil { (Get-MirrorDifference $oldLeader $follower) -eq '' } 60) "$($follower.Name) mirrors the 1.6.20 leader"
    $ids = @((Get-Lists $oldLeader) | ForEach-Object { "$($_.Name)=$($_.LeaderId)" })
    $mineToo = 'file://D:\Music\Upgrade\mine too.flac'
    Add-Items $follower (Find-Index $follower 'Two' 'mirror') @($mineToo)
    Start-Sleep -Seconds 3
    [void](Show-Console $follower 'before the leader upgrade')
    $stopped = Stop-Rig $oldLeader
    Assert-Rig $stopped.Clean "$($oldLeader.Name) closed cleanly"
    $newLeader = New-Upgraded 'up-leader-2x86' '2.26.3-x86' $oldLeader.Profile
    $idsAfter = @((Get-Lists $newLeader) | ForEach-Object { "$($_.Name)=$($_.LeaderId)" })
    Note "playlist ids before the upgrade: $($ids -join ', ')"
    Note "playlist ids after the upgrade: $($idsAfter -join ', ')"
    $listening = Wait-RigUntil { (Read-Status $newLeader) -like ($say.Listening -f $port) } 45
    Assert-Rig $listening "$($newLeader.Name) is the leader again without being set up again: '$(Read-Status $newLeader)'"
    $synced = Wait-RigUntil { (Get-MirrorDifference $newLeader $follower @() $mineToo) -eq '' -and (Read-Status $follower) -like $say.Connected } 90
    Assert-Rig $synced "$($follower.Name) follows the upgraded leader and is in step: '$(Read-Status $follower)' $(Get-MirrorDifference $newLeader $follower @() $mineToo)"
    Assert-Rig ((Get-LocalCopies $follower).Count -eq 0) "$($follower.Name): no local copy was made"
    $held = Get-Holders $follower $mineToo
    Assert-Rig ($held.Count -eq 1 -and $held[0].Mirror) "$($follower.Name): its added track is still there, in its mirror"
    [void](Show-Console $follower 'after the leader upgrade')

    Close-Rigs @($follower, $newLeader)
    foreach ($rig in @($leader, $old, $oldLeader) + $upgraded) { Assert-NoCrash $rig }
} catch {
    Assert-Rig $false "upgrade stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'upgrade-stopped.png')
} finally {
    Complete-RigRun $Out
}

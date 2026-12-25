#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$port = 48173

function Songs([string[]]$names) {
    return @($names | ForEach-Object { "file://D:\Music\Status\$_.flac" })
}

function Show-Tooltip($rig, [IntPtr]$window, [string]$name, [string]$shot) {
    $row = @((Get-PanelRows $window) | Where-Object { $_.Name -ceq $name })
    if ($row.Count -eq 0) { Note "$($rig.Name) no row '$name' to hover"; return '' }
    $header = [RigScreen]::Bounds([RigScreen]::Child($window, 'SysHeader32'))
    $x = $header[0] + 270
    $y = $row[0].Top + [int]($row[0].Height / 2)
    [RigScreen]::MoveTo(3, 3)
    Start-Sleep -Milliseconds 500
    [void][RigScreen]::Front($window)
    $refused = [RigScreen]::Refusal($window, $x, $y)
    if ($refused) { Note "$($rig.Name) before hovering ${name}: $refused" }
    [RigScreen]::MoveTo($x - 40, $y)
    Start-Sleep -Milliseconds 300
    [RigScreen]::MoveTo($x, $y)
    Start-Sleep -Milliseconds 1500
    $text = @([RigScreen]::Tooltips([uint32]$rig.Process.Id) | Where-Object { $_ -ne '' }) -join ' | '
    Note "$($rig.Name) tooltip over '$name': $text"
    Save-Screen $shot
    return $text
}

try {
    $leader = New-Instance 'status-leader-2.26.3-x64' '2.26.3-x64'
    $one = New-Instance 'status-follower-1.6.20' '1.6.20'
    $two = New-Instance 'status-follower-2.26.3-x86' '2.26.3-x86'
    $followers = @($one, $two)

    [void](Add-Playlist $leader 'Rock' (Songs 'r1', 'r2', 'r3'))
    [void](Add-Playlist $leader 'Jazz' (Songs 'j1', 'j2'))
    [void](Add-Playlist $leader 'Blues' (Songs 'b1', 'b2'))
    [void](Add-Playlist $leader 'Pop' (Songs 'p1', 'p2'))
    [void](Add-Playlist $leader 'Selection' (Songs 's1'))
    $smart = Add-Playlist $leader 'Smart'
    [void](Invoke-Driver $leader 'autoplaylist' @("$smart", 'ALL'))
    foreach ($follower in $followers) {
        [void](Add-Playlist $follower 'Mine' (Songs 'm1'))
        [void](Add-Playlist $follower 'Pop' (Songs 'own-pop'))
    }

    Write-Rig '---- the leader, its panel before and after it shares'
    $panel = Open-Panel $leader
    Assert-Rig ($panel -ne [IntPtr]::Zero) 'leader: the Unison Playlist Manager opens'
    Test-Column 'leader' 'while Off' $panel @{ Rock = ''; Selection = ''; Smart = '' }
    Close-Panel $leader
    Set-Leader $leader $port
    $panel = Open-Panel $leader
    Test-Column 'leader' 'as Leader' $panel @{ Rock = $sync.Shared; Jazz = $sync.Shared; Blues = $sync.Shared; Pop = $sync.Shared; Selection = $sync.NotShared; Smart = $sync.NotShared }
    [void](Show-Tooltip $leader $panel 'Selection' 'leader-1-tooltip-selection')
    [void](Show-Tooltip $leader $panel 'Smart' 'leader-2-tooltip-smart')
    [void][RigScreen]::Front($panel)
    Save-Screen 'leader-3-column'
    Close-Panel $leader

    foreach ($follower in $followers) {
        $label = $follower.Name
        Set-Follower $follower $port
        Assert-Rig (Wait-RigUntil { (Test-List $follower 'Rock') -and (Test-List $follower 'Jazz') -and (Test-List $follower 'Blues') } 30) "${label}: the mirrors arrived"
        Start-Sleep -Seconds 2
        [void](Invoke-Driver $follower 'removeitems' @("$(Find-Index $follower 'Rock')", '0', '1'))
        $jazz = Find-Index $follower 'Jazz'
        $lock = (Invoke-Driver $follower 'probelock' @("$jazz", 'Status probe'))[0]
        Assert-Rig ($lock -eq 'installed') "${label}: another component's lock on Jazz ($lock)"
        Start-Sleep -Seconds 4

        Write-Rig "---- $label, words"
        $panel = Open-Panel $follower
        Assert-Rig ($panel -ne [IntPtr]::Zero) "${label}: the Unison Playlist Manager opens"
        Test-Column $label 'with words' $panel @{ Mine = ''; Pop = $sync.Decision; Rock = $sync.Edited; Jazz = $sync.Held; Blues = $sync.Synced }
        [void][RigScreen]::Front($panel)
        Save-Screen "$label-1-words"
        $text = Show-Tooltip $follower $panel 'Rock' "$label-2-tooltip-rock"
        Assert-Rig ($text -like ($say.TooltipRemoved -f 1)) "${label}: the tooltip over Rock says what was changed here ('$text')"
        [void](Show-Tooltip $follower $panel 'Jazz' "$label-3-tooltip-jazz")
        [void](Show-Tooltip $follower $panel 'Pop' "$label-4-tooltip-pop")
        [void](Show-Tooltip $follower $panel 'Blues' "$label-5-tooltip-blues")

        [void](Invoke-Driver $follower 'probeunlock' @("$jazz"))
        Test-Column $label 'after Jazz was unlocked' $panel @{ Jazz = $sync.Synced; Rock = $sync.Edited }

        $blues = Find-Index $follower 'Blues'
        [void](Invoke-Driver $follower 'undobackup' @("$blues"))
        [void](Invoke-Driver $follower 'moveitem' @("$blues", '1', '0'))
        Test-Column $label 'after a track of Blues was moved' $panel @{ Blues = $sync.Edited; Rock = $sync.Edited }
        [void](Invoke-Driver $follower 'undo' @("$blues"))
        Test-Column $label 'after the move was undone' $panel @{ Blues = $sync.Synced; Rock = $sync.Edited }
        Close-Panel $follower
    }

    Write-Rig '---- the leader closes, the followers go offline'
    $stopped = Stop-Rig $leader
    Assert-Rig $stopped.Clean "leader closes cleanly ($($stopped.Milliseconds) ms)"
    Assert-NoCrash $leader
    foreach ($follower in $followers) {
        $label = $follower.Name
        $panel = Open-Panel $follower
        Test-Column $label 'with the leader closed' $panel @{ Mine = ''; Pop = $sync.Decision; Rock = $sync.Offline; Jazz = $sync.Offline; Blues = $sync.Offline }
        [void][RigScreen]::Front($panel)
        Save-Screen "$label-8-offline"
        $text = Show-Tooltip $follower $panel 'Rock' "$label-9-tooltip-offline"
        Assert-Rig ($text -like ($say.TooltipOffline -f 1)) "${label}: the offline tooltip keeps the change count ('$text')"
        Close-Panel $follower
    }

    Close-Rigs $followers
} catch {
    Assert-Rig $false "status stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'status-stopped.png')
} finally {
    Complete-RigRun $Out
}

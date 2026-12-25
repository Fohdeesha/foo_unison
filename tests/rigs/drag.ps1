#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$port = 48264

function Get-Main($rig) {
    return [RigScreen]::MainWindow([uint32]$rig.Process.Id)
}

function Show-Main($rig) {
    $main = Get-Main $rig
    if ($main -eq [IntPtr]::Zero) { return $main }
    $area = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    [RigScreen]::Place($main, $area.Left + 40, $area.Top + 20, [Math]::Min(1100, $area.Width - 80), [Math]::Min(820, $area.Height - 40))
    Start-Sleep -Milliseconds 500
    [void][RigScreen]::Front($main)
    return $main
}

function Find-Row($rows, [string]$label) {
    $found = @($rows | Where-Object { $_.Height -gt 0 -and "$($_.Name) $($_.Description)" -match "(^|[^0-9A-Za-z])$([regex]::Escape($label))([^0-9A-Za-z]|$)" })
    if ($found.Count -eq 0) { return $null }
    return $found[0]
}

function Find-PlaylistView($rig, $main, [string[]]$labels, [bool]$describe) {
    foreach ($window in [RigScreen]::Descendants($main)) {
        if ($describe) { Note "$($rig.Name) child: $([RigScreen]::Describe($window))" }
        $rows = Read-Rows $window
        if ($rows.Count -lt $labels.Count) { continue }
        $missing = @($labels | Where-Object { -not (Find-Row $rows $_) })
        if ($missing.Count -eq 0) { return $window }
    }
    return [IntPtr]::Zero
}

function Get-Labels([string[]]$paths) {
    return ,@($paths | ForEach-Object { [IO.Path]::GetFileNameWithoutExtension($_) })
}

$script:described = @{}

function Get-Kind([string]$name) {
    if ($name -ceq 'Own') { return 'own' }
    return 'mirror'
}

function Invoke-Drag($rig, [string]$name, [string]$label, [string]$onto, [string]$side, [string[]]$expected, [string]$what, [bool]$selectFirst = $true) {
    $kind = Get-Kind $name
    $index = Find-Index $rig $name $kind
    [void](Invoke-Driver $rig 'activate' @("$index"))
    Start-Sleep -Milliseconds 600
    $main = Show-Main $rig
    if ($main -eq [IntPtr]::Zero) { Assert-Rig $false "$($rig.Name): no main window to drag in"; return }
    $before = Get-List $rig $name $kind
    $labels = Get-Labels $before.Paths
    $describe = -not $script:described.ContainsKey($rig.Name)
    $view = Find-PlaylistView $rig $main $labels $describe
    $script:described[$rig.Name] = $true
    if ($view -eq [IntPtr]::Zero) { Assert-Rig $false "$($rig.Name): found the playlist view showing $name"; Save-Screen "$($rig.Name)-no-view-$name"; return }
    $rows = Read-Rows $view
    if ($describe) {
        Note "$($rig.Name) playlist view: $([RigScreen]::Describe($view))"
        foreach ($row in $rows) { Note "$($rig.Name) row: [$($row.Name)] [$($row.Description)] at $($row.Left),$($row.Top),$($row.Width),$($row.Height) state $($row.State)" }
    }
    $from = Find-Row $rows $label
    $to = Find-Row $rows $onto
    if (-not $from -or -not $to) { Assert-Rig $false "$($rig.Name): rows '$label' and '$onto' found in the view of $name"; return }
    $x = $from.Left + [int]([Math]::Min(160, $from.Width / 3))
    $y1 = $from.Top + [int]($from.Height / 2)
    $y2 = if ($side -eq 'above') { $to.Top + [int]($to.Height / 4) } else { $to.Top + $to.Height + [int]($to.Height / 2) }
    [void](Get-ConsoleLines $rig -Clear)
    [void][RigScreen]::Front($main)
    $selected = if ($selectFirst) { $label } else { $onto }
    $clicked = [RigScreen]::Click($main, $x, $(if ($selectFirst) { $y1 } else { $to.Top + [int]($to.Height / 2) }))
    Assert-Rig ($clicked -eq '') "$($rig.Name): clicked '$selected' in $name to select it$(if ($clicked) { ': ' + $clicked })"
    Start-Sleep -Milliseconds 900
    Save-Screen "$($rig.Name)-$name-$label-before"
    [void](Invoke-Driver $rig 'events' @('on'))
    [void][RigScreen]::Front($main)
    $sent = [RigScreen]::Drag($main, $x, $y1, $x, $y2)
    Assert-Rig ($sent -eq '') "$($rig.Name): dragged '$label' $side '$onto' in $name with the mouse ($x,$y1 to $x,$y2)$(if ($sent) { ': ' + $sent })"
    $dropped = Wait-RigUntil { Test-Same (Get-List $rig $name) $expected $kind } 4
    $events = Invoke-Driver $rig 'events'
    [void](Invoke-Driver $rig 'events' @('off'))
    Note "$($rig.Name) playlist events from the drag: $($events -join ' | ')"
    $marked = @((Read-Rows $view) | Where-Object { $_.Height -gt 0 -and $_.Name -ne 'Columns Header' -and ([int]$_.State -band 2) -ne 0 })
    Note "$($rig.Name) rows selected after the drag in ${name}: $(@($marked | ForEach-Object { $_.Name }) -join ' | ')"
    if ($selectFirst) {
        Assert-Rig $dropped "$($rig.Name): foobar2000 took the drag in $name ($(Seen (Get-List $rig $name)))"
    } else {
        Assert-Rig ($marked.Count -gt 1) "$($rig.Name): pressing on '$label', which was not selected, and dragging selected $($marked.Count) rows instead of moving it"
    }
    Save-Screen "$($rig.Name)-$name-$label-after"
    Assert-Stays $rig $name $expected "$what, and it stays that way" 7 $kind
    $copies = Get-LocalCopies $rig
    Assert-Rig ($copies.Count -eq 0) "$($rig.Name): no local copy was made ($($copies -join ', '))"
    $lines = Get-ConsoleLines $rig
    Note "$($rig.Name) console after the drag in ${name}: $($lines -join ' | ')"
}

try {
    $leader = New-Instance 'drag-leader-1.6.20' '1.6.20'
    $one = New-Instance 'drag-follower-1.6.20' '1.6.20'
    $two = New-Instance 'drag-follower-2.26.3-x86' '2.26.3-x86'
    $three = New-Instance 'drag-follower-2.26.3-x64' '2.26.3-x64'
    $followers = @($one, $two, $three)

    foreach ($name in @('Rock', 'Jazz', 'Blues', 'Pop', 'Soul')) { [void](Add-Playlist $leader $name (Tracks $name (1..6))) }
    Set-Leader $leader $port

    Write-Rig '---- three followers; Jazz and Soul edited by a removal, Blues by an addition, Pop by a move'
    foreach ($follower in $followers) {
        [void](Add-Playlist $follower 'Own' (Tracks 'Own' (1..6)))
        Set-Follower $follower $port
        foreach ($name in @('Rock', 'Jazz', 'Blues', 'Pop', 'Soul')) { Assert-List $follower $name (Tracks $name (1..6)) "$name arrived" 30 }
        Start-Sleep -Seconds 2
        [void](Invoke-Driver $follower 'removeitems' @("$(Find-Index $follower 'Jazz')", '1', '1'))
        [void](Invoke-Driver $follower 'removeitems' @("$(Find-Index $follower 'Soul')", '1', '1'))
        Add-Items $follower (Find-Index $follower 'Blues') @(Mine 'blues')
        [void](Invoke-Driver $follower 'moveitem' @("$(Find-Index $follower 'Pop')", '1', '0'))
    }
    $bluesMine = @((Tracks 'Blues' (1..6))) + @((Mine 'blues'))
    foreach ($follower in $followers) {
        Assert-Stays $follower 'Jazz' (Tracks 'Jazz' 1, 3, 4, 5, 6) 'Jazz keeps the track I removed out' 5
        Assert-Stays $follower 'Soul' (Tracks 'Soul' 1, 3, 4, 5, 6) 'Soul keeps the track I removed out' 1
        Assert-Stays $follower 'Blues' $bluesMine 'Blues keeps the track I added' 1
        Assert-Stays $follower 'Pop' (Tracks 'Pop' 2, 1, 3, 4, 5, 6) 'Pop keeps my order' 1
    }

    foreach ($follower in $followers) {
        Write-Rig "---- $($follower.Name): a move through the playlist interface in the edited Soul"
        [void](Invoke-Driver $follower 'moveitem' @("$(Find-Index $follower 'Soul')", '3', '0'))
        Assert-Stays $follower 'Soul' (Tracks 'Soul' 5, 1, 3, 4, 6) 'Soul keeps 05 moved to the top'

        Write-Rig "---- $($follower.Name): mouse drags in the playlist view"
        Invoke-Drag $follower 'Jazz' '05' '01' 'above' (Tracks 'Jazz' 1, 3, 4, 5, 6) 'Jazz is unchanged after a drag that started on a track that was not selected' $false
        Invoke-Drag $follower 'Rock' '05' '01' 'above' (Tracks 'Rock' 5, 1, 2, 3, 4, 6) 'the synced Rock keeps 05 dragged to the top'
        Invoke-Drag $follower 'Jazz' '05' '01' 'above' (Tracks 'Jazz' 5, 1, 3, 4, 6) 'Jazz, edited by a removal, keeps 05 dragged to the top'
        Invoke-Drag $follower 'Blues' '05' '01' 'above' (@((Tracks 'Blues' 5, 1, 2, 3, 4, 6)) + @((Mine 'blues'))) 'Blues, edited by an addition, keeps 05 dragged to the top'
        Invoke-Drag $follower 'Pop' '05' '02' 'above' (Tracks 'Pop' 5, 2, 1, 3, 4, 6) 'Pop, edited by a move, keeps 05 dragged to the top'
        Invoke-Drag $follower 'Rock' '06' '05' 'above' (Tracks 'Rock' 6, 5, 1, 2, 3, 4) 'Rock, now edited by the first drag, keeps 06 dragged to the top'
        Invoke-Drag $follower 'Jazz' '01' '06' 'below' (Tracks 'Jazz' 5, 3, 4, 6, 1) 'Jazz keeps 01 dragged to the bottom'
        Invoke-Drag $follower 'Soul' '06' '05' 'above' (Tracks 'Soul' 6, 5, 1, 3, 4) 'Soul, edited by a removal and a move, keeps 06 dragged to the top'
        Invoke-Drag $follower 'Own' '05' '01' 'above' (Tracks 'Own' 5, 1, 2, 3, 4, 6) 'my own playlist keeps 05 dragged to the top'
    }

    Close-Rigs @($leader, $one, $two, $three)
} catch {
    Assert-Rig $false "drag stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'drag-stopped.png')
} finally {
    Complete-RigRun $Out
}

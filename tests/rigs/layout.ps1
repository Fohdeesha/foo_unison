#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [string]$Only = ''
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

function Get-State($rig) {
    $lines = Invoke-Driver $rig 'list'
    return (@($lines | Where-Object { $_.StartsWith("P`t") } | ForEach-Object { $p = $_ -split "`t"; "$($p[2])[$($p[3])$(if ($p[4] -ne '-') { ' ' + $p[4] })]" }) -join ' | ')
}

function Show-Menus([string]$label, [string]$what) {
    Start-Sleep -Milliseconds 500
    foreach ($line in [RigScreen]::Menus()) { Note "$label $what menu: $line" }
}

function Send-Keys($main, [string]$keys) {
    [void][RigScreen]::Front($main)
    [System.Windows.Forms.SendKeys]::SendWait($keys)
    Start-Sleep -Milliseconds 600
}

function Get-Element($main, [string]$class) {
    if ($class -ne 'builtin') { return [RigScreen]::Child($main, $class) }
    foreach ($candidate in @('{4B94B650-C2D8-40de-A0AD-E8FADF62D56C}', 'libPPUI:CListControl')) {
        foreach ($found in [RigScreen]::ChildrenOf($main, $candidate)) {
            $header = [RigScreen]::Child($found, 'SysHeader32')
            if ($header -ne [IntPtr]::Zero -and [RigScreen]::HeaderCount($header) -le 4) { return $found }
        }
    }
    return [IntPtr]::Zero
}

function Get-FirstRow($element) {
    $header = [RigScreen]::Child($element, 'SysHeader32')
    if ($header -eq [IntPtr]::Zero) { return $null }
    $bounds = [RigScreen]::Bounds($header)
    return @(($bounds[0] + 40), ($bounds[3] + 10), $header)
}

function Push-Mouse($main, [int]$x, [int]$y, [string]$what, [switch]$Right) {
    [void][RigScreen]::Front($main)
    $refused = if ($Right) { [RigScreen]::RightClick($main, $x, $y) } else { [RigScreen]::Click($main, $x, $y) }
    if ($refused) { Note "${what}: not clicked, $refused" }
    return ($refused -eq '')
}

$kinds = @(
    @{ kind = 'builtin'; menu = $titleBuiltinPanel; class = 'builtin' },
    @{ kind = 'unison'; menu = $titlePanel; class = $panelClass }
)

try {
    foreach ($build in $builds.Keys) {
        if ($Only -and $build -ne $Only) { continue }
        foreach ($kind in $kinds) {
            $label = "$build-$($kind.kind)"
            Write-Rig "---- $label"
            $rig = New-Rig "layout-$label" $build
            if ($kind.kind -eq 'unison') { Add-Unison $rig }
            try {
                Assert-Rig ((Start-Rig $rig) -ge 0) "$label started"
                Assert-Rig (Close-RigFirstRunDialog $rig) "${label}: closed the first-run appearance dialog"
                foreach ($name in @('Alpha', 'Beta', 'Gamma')) { [void](Invoke-Driver $rig 'create' @($name)) }
                $elementLines = Invoke-Driver $rig 'elements'
                $elements = @($elementLines | Where-Object { $_.StartsWith("E`t") } | ForEach-Object { $p = $_ -split "`t"; [pscustomobject]@{ Guid = $p[1]; Name = $p[2] } })
                Note "${label}: UI elements: $(($elements | ForEach-Object { $_.Name }) -join ', ')"
                $element = @($elements | Where-Object { $_.Name -ceq $kind.menu })
                Assert-Rig ($element.Count -eq 1) "${label}: the element '$($kind.menu)' is offered"
                if ($element.Count -ne 1) { continue }
                Note "${label}: element guid $($element[0].Guid)"
                [void](Invoke-Driver $rig 'copyelement' @($element[0].Guid))
                $menuLines = Invoke-Driver $rig 'menunames'
                $layoutCommands = @($menuLines | Where-Object { $_ -match '(?i)layout' })
                foreach ($line in $layoutCommands) { Note "${label}: main menu command $($line -replace "`t", ' | ')" }
                [void](Invoke-Driver $rig 'mainmenuname' @('Enable layout editing mode'))
                Start-Sleep -Seconds 1
                if (Test-WindowOpen $rig 'Layout Editing Mode') { Note "${label}: the Layout Editing Mode notice closed: $(Invoke-RigButton $rig 'Layout Editing Mode' 'OK')"; Start-Sleep -Milliseconds 500 }
                if (Test-WindowOpen $rig 'Layout Editing Mode') { [void](Close-RigWindow $rig 'Layout Editing Mode'); Start-Sleep -Milliseconds 500 }
                $main = [RigScreen]::MainWindow([uint32]$rig.Process.Id)
                Assert-Rig ($main -ne [IntPtr]::Zero) "${label}: found the main window"
                $bounds = [RigScreen]::Bounds($main)
                $x = [int]($bounds[0] + ($bounds[2] - $bounds[0]) * 0.6)
                $y = [int]($bounds[1] + ($bounds[3] - $bounds[1]) * 0.6)
                Assert-Rig (Push-Mouse $main $x $y "${label}: right-click on the playlist view" -Right) "${label}: right-clicked the playlist view"
                Show-Menus $label 'layout editing, right-click on the playlist view'
                Save-Screen "$label-1-editing-menu"
                $pasted = [RigScreen]::ClickMenuItem('Paste UI Element')
                Assert-Rig $pasted "${label}: Paste chosen in layout editing mode"
                if (-not $pasted) { Close-Menus }
                Start-Sleep -Seconds 1
                [void](Invoke-Driver $rig 'mainmenuname' @('Enable layout editing mode'))
                Start-Sleep -Seconds 1
                $panel = Get-Element $main $kind.class
                Assert-Rig ($panel -ne [IntPtr]::Zero) "${label}: the element is in the main window"
                [void][RigScreen]::Front($main)
                Save-Screen "$label-2-in-layout"
                foreach ($child in [RigScreen]::Descendants($main)) { Note "${label} main window child: $([RigScreen]::Describe($child))" }
                if ($panel -eq [IntPtr]::Zero) { continue }
                $list = [RigScreen]::Child($panel, 'libPPUI:CListControl')
                if ($list -ne [IntPtr]::Zero) { foreach ($row in (Read-Rows $list)) { Note "${label} row: $($row.Name) | $($row.Description)" } }

                Write-Rig "---- $label, the View menu command while the element is in the layout"
                $before = @([RigWindows]::TopLevel([uint32]$rig.Process.Id)).Count
                [void](Invoke-Driver $rig 'mainmenuname' @($kind.menu))
                Start-Sleep -Milliseconds 300
                Save-Screen "$label-3-view-command"
                Start-Sleep -Seconds 1
                $windows = @([RigWindows]::TopLevel([uint32]$rig.Process.Id) | ForEach-Object { [RigScreen]::Title($_) })
                Note "${label}: after the View command: $($windows.Count) windows ($before before): $($windows -join ' / ')"
                $popup = Test-WindowOpen $rig $kind.menu
                Note "${label}: a separate '$($kind.menu)' window: $(if ($popup) { 'opened' } else { 'none' })"
                if ($popup) { [void](Close-RigWindow $rig $kind.menu); Start-Sleep -Milliseconds 400 }

                Write-Rig "---- $label, keys in the layout"
                $first = Get-FirstRow $panel
                Assert-Rig ($null -ne $first) "${label}: the element has a header"
                if ($null -eq $first) { continue }
                [void](Push-Mouse $main $first[0] ($first[1] + 19) "${label}: click on the second row")
                Start-Sleep -Milliseconds 400
                Note "${label}: after clicking the second row: $(Get-State $rig)"
                Send-Keys $main '^n'
                $edit = [RigScreen]::Child($panel, 'Edit')
                Note "${label}: after Ctrl+N: $(if ($edit -ne [IntPtr]::Zero) { 'an edit box is open' } else { 'no edit box' }); $(Get-State $rig)"
                Send-Keys $main '{ESC}'
                Send-Keys $main '{F2}'
                $edit = [RigScreen]::Child($panel, 'Edit')
                Note "${label}: after F2: $(if ($edit -ne [IntPtr]::Zero) { 'an edit box is open' } else { 'no edit box' })"
                Send-Keys $main '{ESC}'
                Send-Keys $main '{HOME}{ENTER}'
                Note "${label}: after Home, Enter: $(Get-State $rig)"
                Send-Keys $main '{DEL}'
                Note "${label}: after Del: $(Get-State $rig)"

                Write-Rig "---- $label, a column turned on, then a restart"
                $front = [RigScreen]::Front($main)
                $headerBounds = [RigScreen]::Bounds($first[2])
                Note "${label}: header at $($headerBounds -join ','), main window in front $front, point on it $([RigScreen]::PointIn($main, $headerBounds[0] + 30, $headerBounds[1] + 8))"
                [void](Push-Mouse $main ($headerBounds[0] + 30) ($headerBounds[1] + 8) "${label}: right-click on the header" -Right)
                Start-Sleep -Milliseconds 500
                Save-Screen "$label-3b-header-menu"
                Show-Menus $label 'header'
                $opened = [RigScreen]::ClickMenuItem('Columns')
                Start-Sleep -Milliseconds 500
                Show-Menus $label 'header, Columns'
                $chosen = [RigScreen]::ClickMenuItem('Duration')
                Close-Menus
                Start-Sleep -Milliseconds 500
                $columns = [RigScreen]::HeaderCount([RigScreen]::Child($panel, 'SysHeader32'))
                Note "${label}: Columns opened $opened, Duration chosen $chosen, columns now $columns"
                $stopped = Stop-Rig $rig
                Assert-Rig $stopped.Clean "$label closed cleanly"
                Assert-Rig ((Start-Rig $rig) -ge 0) "$label started again"
                Start-Sleep -Seconds 2
                $main = [RigScreen]::MainWindow([uint32]$rig.Process.Id)
                $panel = Get-Element $main $kind.class
                Assert-Rig ($panel -ne [IntPtr]::Zero) "${label}: the element is still in the layout after the restart"
                if ($panel -ne [IntPtr]::Zero) {
                    $after = [RigScreen]::HeaderCount([RigScreen]::Child($panel, 'SysHeader32'))
                    Note "${label}: columns after the restart: $after"
                    Assert-Rig ($after -eq $columns) "${label}: the column choice was kept in the layout ($after of $columns)"
                }
                [void][RigScreen]::Front($main)
                Save-Screen "$label-4-after-restart"
                $stopped = Stop-Rig $rig
                Assert-Rig $stopped.Clean "$label closed cleanly after the restart"
                Assert-NoCrash $rig
            } finally {
                Close-Menus
                Stop-RigHard $rig
            }
        }
    }
} catch {
    Assert-Rig $false "layout stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'layout-stopped.png')
} finally {
    Complete-RigRun $Out
}

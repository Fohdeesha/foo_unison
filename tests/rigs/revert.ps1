#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$port = 48263

function Assert-Backup($rig, [int]$count, [hashtable]$expected, [string]$what) {
    [void](Wait-RigUntil { (Find-Backups $rig $reason.Exact).Count -ge $count } 15)
    $saved = Find-Backups $rig $reason.Exact
    Assert-Rig ($saved.Count -eq $count) "$($rig.Name): $count backup(s) before making exact copies ($(@($saved | ForEach-Object { $_.Name }) -join ', '))"
    if ($saved.Count -lt $count) { return }
    $folder = $saved[$count - 1]
    $files = $folder.Files.ToArray()
    $unread = @($files | Where-Object { $_.Problem -ne '-' } | ForEach-Object { "$($_.Name): $($_.Problem)" })
    Assert-Rig ($unread.Count -eq 0) "$($rig.Name): every file of '$($folder.Name)' reads back ($($unread -join '; '))"
    $wanted = @($expected.Keys | ForEach-Object { [pscustomobject]@{ Name = $_; Paths = [string[]]$expected[$_] } })
    $held = Compare-RigLists $wanted $files
    Assert-Rig ($held -eq '') "$($rig.Name): $what ($(@($files | ForEach-Object { "$($_.Name): $(Short $_.Paths)" }) -join '; '))$(if ($held) { ' - ' + $held })"
}

try {
    $leader = New-Instance 'revert-leader-1.6.20' '1.6.20'
    $one = New-Instance 'revert-follower-1.6.20' '1.6.20'
    $two = New-Instance 'revert-follower-2.26.3-x86' '2.26.3-x86'
    $three = New-Instance 'revert-follower-2.26.3-x64' '2.26.3-x64'
    $followers = @($one, $two, $three)

    [void](Add-Playlist $leader 'Rock' (Tracks 'Rock' (1..4)))
    [void](Add-Playlist $leader 'Jazz' (Tracks 'Jazz' (1..3)))
    [void](Add-Playlist $leader 'Blues' (Tracks 'Blues' (1..3)))
    [void](Add-Playlist $leader 'Pop' (Tracks 'Pop' (1..2)))
    [void](Add-Playlist $leader 'Soul' (Tracks 'Soul' (1..3)))
    [void](Add-Playlist $leader 'Folk' (Tracks 'Folk' (1..2)))
    foreach ($follower in $followers) { [void](Add-Playlist $follower 'Mine' @(Mine 'm1')) }

    Write-Rig '---- the leader while Off and as Leader: no Revert to leader in its menu'
    $panel = Open-Panel $leader
    Assert-Rig ($panel -ne [IntPtr]::Zero) "$($leader.Name): the Unison Playlist Manager opens"
    $items = Open-RowMenu $leader $panel 'Rock'
    Assert-Rig ($items.Count -gt 0 -and $null -eq (Get-ItemFlags $items $menuRevert)) "$($leader.Name) while Off: the menu on Rock opened and has no '$menuRevert'"
    Close-Panel $leader
    Set-Leader $leader $port
    $panel = Open-Panel $leader
    Test-Column $leader.Name 'as Leader' $panel @{ Rock = $sync.Shared; Folk = $sync.Shared }
    $items = Open-RowMenu $leader $panel 'Rock'
    Assert-Rig ($items.Count -gt 0 -and $null -eq (Get-ItemFlags $items $menuRevert)) "$($leader.Name) as Leader: the menu on Rock opened and has no '$menuRevert'"
    Close-Panel $leader

    Write-Rig '---- three followers, each with changes of its own in four mirrors and a renamed one'
    foreach ($follower in $followers) {
        Set-Follower $follower $port
        Assert-List $follower 'Rock' (Tracks 'Rock' (1..4)) 'Rock arrived' 30
        Assert-List $follower 'Folk' (Tracks 'Folk' (1..2)) 'Folk arrived' 30
        Start-Sleep -Seconds 2
        $rock = Find-Index $follower 'Rock'
        [void](Invoke-Driver $follower 'removeitems' @("$rock", '0', '1'))
        Add-Items $follower $rock @(Mine 'rock') '1'
        [void](Invoke-Driver $follower 'moveitem' @("$(Find-Index $follower 'Jazz')", '2', '0'))
        [void](Invoke-Driver $follower 'removeitems' @("$(Find-Index $follower 'Blues')", '1', '1'))
        Add-Items $follower (Find-Index $follower 'Soul') @(Mine 'soul')
        [void](Invoke-Driver $follower 'rename' @("$(Find-Index $follower 'Folk')", 'Folk mine'))
    }
    $rockMine = @((Tracks 'Rock' 2)) + @((Mine 'rock')) + @((Tracks 'Rock' 3, 4))
    $soulMine = @((Tracks 'Soul' (1..3))) + @((Mine 'soul'))
    foreach ($follower in $followers) {
        Assert-List $follower 'Rock' $rockMine 'Rock keeps a removed and an added track'
        Assert-List $follower 'Jazz' (Tracks 'Jazz' 3, 1, 2) 'Jazz keeps my order'
        Assert-List $follower 'Blues' (Tracks 'Blues' 1, 3) 'Blues keeps a removed track out'
        Assert-List $follower 'Soul' $soulMine 'Soul keeps an added track'
        Assert-List $follower 'Folk' (Tracks 'Folk' (1..2)) 'the renamed Folk was put back'
        $copy = Get-List $follower 'Folk mine'
        Assert-Rig ($copy -and -not $copy.Mirror) "$($follower.Name): the rename was kept as the playlist 'Folk mine' of its own"
        [void](Get-ConsoleLines $follower -Clear)
    }

    foreach ($follower in $followers) {
        $label = $follower.Name
        Write-Rig "---- $label, the menu"
        $panel = Open-Panel $follower
        Assert-Rig ($panel -ne [IntPtr]::Zero) "${label}: the Unison Playlist Manager opens"
        Test-Column $label 'with changes' $panel @{ Rock = $sync.Edited; Jazz = $sync.Edited; Blues = $sync.Edited; Soul = $sync.Edited; Pop = $sync.Synced; Folk = $sync.Synced; Mine = ''; 'Folk mine' = '' }
        Save-Screen "$label-1-edited"

        foreach ($name in @('Pop', 'Folk', 'Mine', 'Folk mine')) {
            $items = Open-RowMenu $follower $panel $name
            Assert-Rig (Test-Offered $items $false) "${label}: '$menuRevert' is in the menu on '$name' and greyed ($(Get-ItemFlags $items $menuRevert))"
            Close-Menus
        }
        $list = [RigScreen]::Bounds([RigScreen]::Child($panel, 'libPPUI:CListControl'))
        $items = Open-Menu $follower $panel 'the empty area' ([int]$list[0] + 40) ([int]$list[3] - 20)
        Assert-Rig (Test-Offered $items $false) "${label}: '$menuRevert' is in the menu on the empty area and greyed ($(Get-ItemFlags $items $menuRevert))"
        Close-Menus

        $items = Open-RowMenu $follower $panel 'Rock'
        Save-Screen "$label-2-menu-on-rock"
        $create = Get-ItemPlace $items 'Create new <tab> Ctrl+N'
        $place = Get-ItemPlace $items $menuRevert
        $between = @($items | Where-Object { $_ -match "^$($create + 1): \[\] separator" })
        Assert-Rig ($create -ge 0 -and $place -eq $create + 2 -and $between.Count -eq 1) "${label}: '$menuRevert' follows Create new after a line (Create new at $create, '$menuRevert' at $place)"
        Assert-Rig (Test-Offered $items $true) "${label}: '$menuRevert' is offered on the edited Rock ($(Get-ItemFlags $items $menuRevert))"
        Assert-Rig (Invoke-MenuItem $menuRevert) "${label}: '$menuRevert' chosen on Rock"
        Assert-List $follower 'Rock' (Tracks 'Rock' (1..4)) 'Rock is the leader''s Rock again'
        Test-Column $label 'after Rock was reverted' $panel @{ Rock = $sync.Synced; Jazz = $sync.Edited; Blues = $sync.Edited; Soul = $sync.Edited; Pop = $sync.Synced }
        Assert-List $follower 'Jazz' (Tracks 'Jazz' 3, 1, 2) 'Jazz still has my order'
        Assert-List $follower 'Blues' (Tracks 'Blues' 1, 3) 'Blues still keeps its track out'
        Assert-List $follower 'Soul' $soulMine 'Soul still has my track'
        Assert-Backup $follower 1 @{ Rock = $rockMine } 'the backup holds Rock only, as it was before the revert'
        $lines = Get-ConsoleLines $follower
        $said = @($lines | Where-Object { $_ -like ($say.LogRevertOne -f 'Rock') })
        Assert-Rig ($said.Count -eq 1) "${label}: the console says it reverts Rock ($(@($lines | Where-Object { $_ -like $say.LogRevertAny }) -join ' | '))"
        Save-Screen "$label-3-rock-reverted"

        Write-Rig "---- $label, three selected: two edited and one synced"
        Assert-Rig (Select-Rows $follower $panel @('Jazz', 'Blues', 'Pop')) "${label}: Jazz, Blues and Pop selected"
        $items = Open-RowMenu $follower $panel 'Blues'
        Assert-Rig ((Get-ItemFlags $items 'Activate <tab> Enter') -match 'grayed') "${label}: Activate is greyed with three selected, so the selection held"
        Assert-Rig (Test-Offered $items $true) "${label}: '$menuRevert' is offered with Jazz, Blues and Pop selected ($(Get-ItemFlags $items $menuRevert))"
        Assert-Rig (Invoke-MenuItem $menuRevert) "${label}: '$menuRevert' chosen with three selected"
        Assert-List $follower 'Jazz' (Tracks 'Jazz' (1..3)) 'Jazz is the leader''s Jazz again'
        Assert-List $follower 'Blues' (Tracks 'Blues' (1..3)) 'Blues is the leader''s Blues again'
        Assert-List $follower 'Pop' (Tracks 'Pop' (1..2)) 'Pop is as it was'
        Assert-Stays $follower 'Soul' $soulMine 'Soul, not selected, keeps my track' 4
        Test-Column $label 'after Jazz and Blues were reverted' $panel @{ Rock = $sync.Synced; Jazz = $sync.Synced; Blues = $sync.Synced; Pop = $sync.Synced; Soul = $sync.Edited }
        Assert-Backup $follower 2 @{ Jazz = [string[]](Tracks 'Jazz' 3, 1, 2); Blues = [string[]](Tracks 'Blues' 1, 3) } 'the second backup holds Jazz and Blues only, as they were'
        $lines = Get-ConsoleLines $follower
        $said = @($lines | Where-Object { $_ -like ($say.LogRevertTwo -f 'Jazz', 'Blues') })
        Assert-Rig ($said.Count -eq 1) "${label}: the console says it reverts Jazz and Blues ($(@($lines | Where-Object { $_ -like $say.LogRevertAny }) -join ' | '))"
        $copies = Get-LocalCopies $follower
        Assert-Rig ($copies.Count -eq 0) "${label}: no local copy was made ($($copies -join ', '))"
        Save-Screen "$label-4-three-reverted"
        Close-Panel $follower
    }

    Write-Rig '---- the leader changes Rock and Jazz; the reverted mirrors follow it exactly'
    Add-Items $leader (Find-Index $leader 'Rock') (Tracks 'Rock' 5)
    [void](Invoke-Driver $leader 'removeitems' @("$(Find-Index $leader 'Jazz')", '1', '1'))
    foreach ($follower in $followers) {
        Assert-List $follower 'Rock' (Tracks 'Rock' (1..5)) 'Rock took the leader''s new track'
        Assert-List $follower 'Jazz' (Tracks 'Jazz' 1, 3) 'Jazz took the leader''s removal'
    }

    Write-Rig '---- a change made after a revert is kept in the mirror again'
    foreach ($follower in $followers) {
        [void](Invoke-Driver $follower 'removeitems' @("$(Find-Index $follower 'Rock')", '0', '1'))
        Assert-List $follower 'Rock' (Tracks 'Rock' (2..5)) 'Rock keeps the track I removed out'
        $panel = Open-Panel $follower
        Test-Column $follower.Name 'after another change to Rock' $panel @{ Rock = $sync.Edited; Jazz = $sync.Synced }
        Close-Panel $follower
        $copies = Get-LocalCopies $follower
        Assert-Rig ($copies.Count -eq 0) "$($follower.Name): still no local copy ($($copies -join ', '))"
    }

    Write-Rig '---- the leader closes; Soul is reverted while the leader cannot be reached'
    $stopped = Stop-Rig $leader
    Assert-Rig $stopped.Clean "$($leader.Name) closes cleanly ($($stopped.Milliseconds) ms)"
    foreach ($follower in $followers) {
        $label = $follower.Name
        $panel = Open-Panel $follower
        Test-Column $label 'with the leader closed' $panel @{ Soul = $sync.Offline; Rock = $sync.Offline; Pop = $sync.Offline }
        $items = Open-RowMenu $follower $panel 'Pop'
        Assert-Rig (Test-Offered $items $false) "${label}: '$menuRevert' is greyed on the offline Pop, which has no changes ($(Get-ItemFlags $items $menuRevert))"
        Close-Menus
        $items = Open-RowMenu $follower $panel 'Soul'
        Assert-Rig (Test-Offered $items $true) "${label}: '$menuRevert' is offered on the offline Soul, which has a change ($(Get-ItemFlags $items $menuRevert))"
        Assert-Rig (Invoke-MenuItem $menuRevert) "${label}: '$menuRevert' chosen on the offline Soul"
        Assert-Backup $follower 3 @{ Soul = $soulMine } 'the third backup holds Soul as it was'
        Assert-Stays $follower 'Soul' $soulMine 'Soul waits for the leader as it is' 4
        Save-Screen "$label-5-offline-revert"
        Close-Panel $follower
    }
    Assert-Rig ((Start-Rig $leader) -ge 0) "$($leader.Name) started again"
    Assert-Rig (Open-UnisonPage $leader) "$($leader.Name): the page opens"
    Assert-Rig (Wait-RigUntil { (Get-Status $leader) -like ($say.Listening -f $port) } 20) "$($leader.Name) listens again: '$(Get-Status $leader)'"
    Assert-Rig (Close-UnisonPage $leader) "$($leader.Name): the page closes"
    foreach ($follower in $followers) {
        Assert-List $follower 'Soul' (Tracks 'Soul' (1..3)) 'Soul is the leader''s Soul once the leader is back' 60
        Assert-List $follower 'Rock' (Tracks 'Rock' (2..5)) 'Rock still keeps the track I removed out'
        $panel = Open-Panel $follower
        Test-Column $follower.Name 'with the leader back' $panel @{ Soul = $sync.Synced; Rock = $sync.Edited; Jazz = $sync.Synced }
        Close-Panel $follower
    }

    Write-Rig '---- a follower switched Off: no Revert to leader'
    Assert-Rig (Open-UnisonPage $one) "$($one.Name): the page opens"
    Assert-Rig ((Set-PageChoice $one $idRole $roleOff) -and (Push-RigApply $one)) "$($one.Name): Off applied"
    Assert-Rig (Close-UnisonPage $one) "$($one.Name): the page closes"
    $panel = Open-Panel $one
    $items = Open-RowMenu $one $panel 'Rock'
    Assert-Rig ($items.Count -gt 0 -and $null -eq (Get-ItemFlags $items $menuRevert)) "$($one.Name) while Off: the menu on Rock opened and has no '$menuRevert'"
    Close-Panel $one
    Assert-List $one 'Rock' (Tracks 'Rock' (2..5)) 'switching Off left Rock as it was'

    Close-Rigs @($leader, $one, $two, $three)
} catch {
    Assert-Rig $false "revert stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'revert-stopped.png')
} finally {
    Close-Menus
    Complete-RigRun $Out
}

#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$port = 48341

function Assert-NoItem($rig, [string]$name, [string]$when) {
    $panel = Open-Panel $rig
    $items = Open-RowMenu $rig $panel $name
    Assert-Rig ($items.Count -gt 0 -and $null -eq (Get-ItemFlags $items $menuDetach)) "$($rig.Name) ${when}: the menu on '$name' opened and has no '$menuDetach'"
    Close-Menus
    Close-Panel $rig
}

function Invoke-Detach($rig, $panel, [string]$name) {
    $items = Open-RowMenu $rig $panel $name
    $done = (Test-Offered $items $true $menuDetach) -and (Invoke-MenuItem $menuDetach)
    Assert-Rig $done "$($rig.Name): '$menuDetach' is offered on '$name' and chosen ($(Get-ItemFlags $items $menuDetach))"
    if (-not $done) { Close-Menus; throw "'$menuDetach' could not be chosen" }
}

try {
    $leader = New-Instance 'detach-leader-2.26.3-x64' '2.26.3-x64'
    $followers = @((New-Instance 'detach-follower-1.6.20' '1.6.20'), (New-Instance 'detach-follower-2.26.3-x86' '2.26.3-x86'))
    foreach ($name in 'Synced', 'Edited', 'Locked', 'Clash', 'Free 1', 'Free 2') { [void](Add-Playlist $leader $name (Tracks $name (1..4))) }
    foreach ($follower in $followers) {
        [void](Add-Playlist $follower 'Mine' @(Mine 'm1'))
        [void](Add-Playlist $follower 'Clash' @(Mine 'c1'))
    }
    Assert-NoItem $leader 'Synced' 'while Off'
    Start-Following $leader $followers $port 'Clash'
    Assert-NoItem $leader 'Synced' 'as Leader'

    foreach ($follower in $followers) {
        $label = $follower.Name
        Write-Rig "---- $label, where it is offered"
        [void](Invoke-Driver $follower 'moveitem' @("$(Find-Index $follower 'Edited')", '3', '0'))
        [void](Invoke-Driver $follower 'probelock' @("$(Find-Index $follower 'Locked')", 'Detach probe'))
        $panel = Open-Panel $follower
        Test-Column $label 'before' $panel @{ Synced = $sync.Synced; Edited = $sync.Edited; Locked = $sync.Held; Clash = $sync.Decision; Mine = '' }
        foreach ($name in 'Synced', 'Edited', 'Locked') {
            $items = Open-RowMenu $follower $panel $name
            Assert-Rig (Test-Offered $items $true $menuDetach) "${label}: '$menuDetach' is offered on '$name' ($(Get-ItemFlags $items $menuDetach))"
            if ($name -eq 'Synced') { Assert-Rig ((Get-ItemPlace $items $menuDetach) -eq (Get-ItemPlace $items $menuRevert) + 1) "${label}: it stands right under '$menuRevert' ($(Get-ItemPlace $items $menuRevert), $(Get-ItemPlace $items $menuDetach))" }
            Close-Menus
        }
        foreach ($name in 'Mine', 'Clash') {
            $items = Open-RowMenu $follower $panel $name
            Assert-Rig (Test-Offered $items $false $menuDetach) "${label}: '$menuDetach' is greyed on '$name' ($(Get-ItemFlags $items $menuDetach))"
            Close-Menus
        }
        $list = [RigScreen]::Bounds([RigScreen]::Child($panel, 'libPPUI:CListControl'))
        $items = Open-Menu $follower $panel 'the empty area' ([int]$list[0] + 40) ([int]$list[3] - 20)
        Assert-Rig (Test-Offered $items $false $menuDetach) "${label}: '$menuDetach' is greyed on the empty area ($(Get-ItemFlags $items $menuDetach))"
        Close-Menus

        [void](Get-ConsoleLines $follower -Clear)
        Invoke-Detach $follower $panel 'Synced'
        Invoke-Detach $follower $panel 'Edited'
        Test-Column $label 'after both were detached' $panel @{ Synced = ''; Edited = ''; Locked = $sync.Held; 'Free 1' = $sync.Synced }
        Close-Panel $follower
        foreach ($name in 'Synced', 'Edited') {
            $said = Get-LineCount $follower ($say.LogDetached -f $name)
            Assert-Rig ($said -eq 1) "${label}: the console says once that '$name' is detached ($said)"
        }
        [void](Invoke-Driver $follower 'probeunlock' @("$(Find-Index $follower 'Locked')"))
    }

    Write-Rig '---- the leader goes on, and the followers are started again'
    foreach ($name in 'Synced', 'Edited', 'Free 1') { Add-Items $leader (Find-Index $leader $name) (Tracks $name 5) }
    foreach ($follower in $followers) { Assert-List $follower 'Free 1' (Tracks 'Free 1' (1..5)) 'a mirror takes the change' }
    foreach ($follower in $followers) {
        Assert-Stays $follower 'Synced' (Tracks 'Synced' (1..4)) 'the detached playlist gets no more changes' 3 'own'
        Assert-Rig (Stop-Rig $follower).Clean "$($follower.Name) closes cleanly"
        Assert-Rig ((Start-Rig $follower) -ge 0) "$($follower.Name) started again"
        Wait-Follows $follower
    }
    Add-Items $leader (Find-Index $leader 'Free 1') (Tracks 'Free 1' 6)
    foreach ($follower in $followers) {
        Assert-List $follower 'Free 1' (Tracks 'Free 1' (1..6)) 'a mirror takes the next change after the restart'
        Assert-Stays $follower 'Synced' (Tracks 'Synced' (1..4)) 'after the restart the detached playlist is still left alone' 3 'own'
        Assert-List $follower 'Edited' (Tracks 'Edited' 4, 1, 2, 3) 'and so is the edited one, with my order' 5 'own'
        foreach ($name in 'Synced', 'Edited') { Assert-Rig ((Find-Lists $follower $name).Count -eq 1) "$($follower.Name): no mirror of '$name' came beside it" }
    }

    Write-Rig '---- Mirror again: one that holds the leader''s tracks, and one that does not'
    [void](Invoke-Driver $leader 'removeitems' @("$(Find-Index $leader 'Synced')", '4', '1'))
    foreach ($follower in $followers) {
        Open-Decisions $follower
        $listed = Get-SkippedNames $follower
        Assert-Rig ($listed.Count -eq 2 -and $listed -ccontains 'Synced' -and $listed -ccontains 'Edited') "$($follower.Name): both are listed as not mirrored here ($($listed -join ', '))"
        $before = Get-Clashes $follower
        Start-Sleep -Seconds 2
        Assert-Rig (Push-AnswerFor $follower $idSkippedList 'Synced' $idAgain) "$($follower.Name): Mirror again pressed for 'Synced'"
        Assert-List $follower 'Synced' (Tracks 'Synced' (1..4)) 'the one with the leader''s tracks is the mirror again, without a question'
        Assert-Rig ((Get-Clashes $follower) -eq $before) "$($follower.Name): nothing new to decide ($before)"
        Assert-Rig (Push-AnswerFor $follower $idSkippedList 'Edited' $idAgain) "$($follower.Name): Mirror again pressed for 'Edited'"
        Assert-Rig (Wait-RigUntil { (Get-Clashes $follower) -eq $before + 1 } 15) "$($follower.Name): the one with other tracks is asked about ($(Get-Clashes $follower))"
        Assert-List $follower 'Edited' (Tracks 'Edited' 4, 1, 2, 3) 'and stays as it is until then' 5 'own'
        Assert-Rig (Close-Decisions $follower) "$($follower.Name): the decisions window closes"
    }
    Add-Items $leader (Find-Index $leader 'Synced') (Tracks 'Synced' 6)
    foreach ($follower in $followers) { Assert-List $follower 'Synced' (Tracks 'Synced' 1, 2, 3, 4, 6) 'the one mirrored again takes changes again' }

    foreach ($follower in $followers) {
        Set-RoleOff $follower
        Assert-NoItem $follower 'Synced' 'while Off'
    }
    Close-Rigs (@($leader) + $followers)
} catch {
    Assert-Rig $false "detach stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'detach-stopped.png')
} finally {
    Close-Menus
    Complete-RigRun $Out
}

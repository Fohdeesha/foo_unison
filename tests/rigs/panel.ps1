#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$port = 48411
$music = Join-Path $rigFolder 'panel-music'
$many = 2500
$big = 40000

function Start-Typing($rig, $panel, [string]$name) {
    $point = Get-RowPoint $panel $name
    if (-not $point -or -not [RigScreen]::Front($panel)) { return $false }
    if ([RigScreen]::Click($panel, $point[0], $point[1])) { return $false }
    Start-Sleep -Milliseconds 700
    [System.Windows.Forms.SendKeys]::SendWait('{F2}')
    if (-not (Wait-RigUntil { [RigScreen]::Child($panel, 'Edit') -ne [IntPtr]::Zero } 4)) { return $false }
    [System.Windows.Forms.SendKeys]::SendWait('^aTyped halfway')
    Start-Sleep -Milliseconds 300
    return ([RigScreen]::Child($panel, 'Edit') -ne [IntPtr]::Zero)
}

function Assert-Dropped($rig, $panel, [string]$when) {
    $closed = Wait-RigUntil { [RigScreen]::Child($panel, 'Edit') -eq [IntPtr]::Zero } 5
    Assert-Rig $closed "$($rig.Name): the box with the half-typed name closed $when"
    if (-not $closed) { [System.Windows.Forms.SendKeys]::SendWait('{ESC}') }
    Start-Sleep -Milliseconds 300
    Assert-Rig (-not (Test-List $rig 'Typed halfway') -and (Test-List $rig 'Mine' 'own')) "$($rig.Name): and no playlist got that name"
}

function Assert-Why($rig, $panel, [string]$name, [string]$pattern) {
    $script:why = ''
    $said = Wait-RigUntil {
        $row = @((Get-PanelRows $panel) | Where-Object { $_.Name -ceq $name })
        $script:why = if ($row.Count) { $row[0].Description } else { '(no row)' }
        $script:why -like $pattern
    } 15
    Assert-Rig $said "$($rig.Name): the description of the row '$name' gives the reason: '$($script:why)'"
}

try {
    New-Item -ItemType Directory -Force $music | Out-Null
    New-Wav (Join-Path $music '0001.wav') 0.02
    $bytes = [IO.File]::ReadAllBytes((Join-Path $music '0001.wav'))
    foreach ($n in 2..$many) { [IO.File]::WriteAllBytes((Join-Path $music ('{0:D4}.wav' -f $n)), $bytes) }

    $leader = New-Instance 'panel-leader-2.26.3-x64' '2.26.3-x64'
    $followers = @((New-Instance 'panel-follower-1.6.20' '1.6.20'), (New-Instance 'panel-follower-2.26.3-x86' '2.26.3-x86'))
    foreach ($name in 'Goes 1', 'Goes 2', 'Edited', 'Locked', 'Same', 'Painted', 'Asked', 'Big') { [void](Add-Playlist $leader $name (Tracks $name (1..3))) }
    foreach ($follower in $followers) {
        [void](Add-Playlist $follower 'Asked' @(Mine 'asked'))
        [void](Add-Playlist $follower 'Drop here' @())
        [void](Add-Playlist $follower 'Mine' @(Mine 'm1'))
    }
    Start-Following $leader $followers $port 'Asked'

    $turn = 0
    foreach ($follower in $followers) {
        $turn++
        $label = $follower.Name
        Write-Rig "---- $label, a name being typed when the list changes"
        $panel = Open-Panel $follower
        Assert-Rig (Start-Typing $follower $panel 'Mine') "${label}: F2 on 'Mine' and half a name typed"
        [void](Add-Playlist $leader "Arrives $turn" (Tracks 'Arrives' (1..3)))
        Assert-Rig (Wait-RigUntil { Test-List $follower "Arrives $turn" 'mirror' } 20) "${label}: a playlist of the leader arrives"
        Assert-Dropped $follower $panel 'when a playlist arrived'
        Assert-Rig (Start-Typing $follower $panel 'Mine') "${label}: F2 on 'Mine' and half a name typed"
        [void](Invoke-Driver $leader 'remove' @("$(Find-Index $leader "Goes $turn")"))
        Assert-Rig (Wait-RigUntil { -not (Test-List $follower "Goes $turn") } 20) "${label}: a mirror goes with the leader's playlist"
        Assert-Dropped $follower $panel 'when one went'
        Assert-Rig (Start-Typing $follower $panel 'Mine') "${label}: F2 on 'Mine' and half a name typed"
        [void](Invoke-Driver $follower 'moveplaylist' @('0', '3'))
        Assert-Dropped $follower $panel 'when one was moved'

        Write-Rig "---- $label, what the screen itself shows"
        [void][RigScreen]::Front($panel)
        [RigScreen]::MoveTo(5, 5)
        $row = @((Get-PanelRows $panel) | Where-Object { $_.Name -ceq 'Painted' })[0]
        Start-Sleep -Milliseconds 700
        $shown = [RigScreen]::Pixels($row.Left, $row.Top, $row.Width, $row.Height)
        Start-Sleep -Milliseconds 700
        Assert-Rig ([RigScreen]::Different($shown, [RigScreen]::Pixels($row.Left, $row.Top, $row.Width, $row.Height)) -eq 0) "${label}: the row 'Painted' stands still while nothing changes"
        [void](Invoke-Driver $follower 'moveitem' @("$(Find-Index $follower 'Painted')", '2', '0'))
        $painted = Wait-RigUntil { [RigScreen]::Different($shown, [RigScreen]::Pixels($row.Left, $row.Top, $row.Width, $row.Height)) -gt 0 } 3
        Save-Screen "$label-painted"
        Assert-Rig $painted "${label}: after an edit the row is painted anew within 3 s, with no mouse and no key"

        Write-Rig "---- $label, the reasons in the row's description"
        [void](Invoke-Driver $follower 'removeitems' @("$(Find-Index $follower 'Edited')", '1', '1'))
        [void](Invoke-Driver $follower 'probelock' @("$(Find-Index $follower 'Locked')", 'Panel probe'))
        Assert-Why $follower $panel 'Same' $say.WhySynced
        Assert-Why $follower $panel 'Edited' ($say.WhyEdited -f 1)
        Assert-Why $follower $panel 'Locked' $say.WhyLocked
        Assert-Why $follower $panel 'Asked' $say.WhyDecision
        $mine = @((Get-PanelRows $panel) | Where-Object { $_.Name -ceq 'Mine' })
        Assert-Rig ($mine.Count -eq 1 -and $mine[0].Description -notlike '*Sync: *') "${label}: a playlist of my own has no reason ($(if ($mine.Count) { $mine[0].Description }))"

        Write-Rig "---- $label, a folder of $many files dropped on a playlist while the list changes"
        $list = [RigScreen]::Child($panel, 'libPPUI:CListControl')
        $point = Get-RowPoint $panel 'Drop here'
        $answer = Invoke-Driver $follower 'dropfiles' @("$($list.ToInt64())", "$($point[0])", "$($point[1])", $music) 60
        Note "${label}: the drop answered $($answer -join ', ' -replace "`t", ' ')"
        $early = Get-Count $follower 'Drop here'
        $from = Find-Index $follower 'Drop here' 'own'
        [void](Invoke-Driver $follower 'moveplaylist' @("$from", '0'))
        Assert-Rig ($early -lt $many) "${label}: the files were still being read when the playlist moved ($early of $many were in)"
        Assert-Rig (Wait-RigUntil { (Get-Count $follower 'Drop here') -eq $many } 60) "${label}: all of them went into the playlist they were dropped on ($(Get-Count $follower 'Drop here'))"
        $others = @((Get-Heads $follower) | Where-Object { $_.Name -cne 'Drop here' -and $_.Count -gt 100 -and $_.Name -cne 'Big' })
        Assert-Rig ($others.Count -eq 0) "${label}: and none into another ($(@($others | ForEach-Object { "$($_.Name) $($_.Count)" }) -join ', '))"
        Close-Panel $follower
        [void](Invoke-Driver $follower 'probeunlock' @("$(Find-Index $follower 'Locked')"))
    }

    Write-Rig "---- $big tracks on their way"
    $panels = @{}
    $watches = @{}
    foreach ($follower in $followers) {
        $panels[$follower.Name] = Open-Panel $follower
        $place = [array]::IndexOf([string[]]@((Get-PanelRows $panels[$follower.Name]) | ForEach-Object { $_.Name }), 'Big')
        if ($place -lt 0) { throw "$($follower.Name): no row 'Big'" }
        $watches[$follower.Name] = New-Object RigRowWatch ([RigScreen]::Child($panels[$follower.Name], 'libPPUI:CListControl')), $place
    }
    [void](Add-Paths $leader (Find-Index $leader 'Big') @(1..$big | ForEach-Object { "file://D:\Music\Big\{0:D5} a rather long name so that it takes a while to send.flac" -f $_ }))
    foreach ($follower in $followers) {
        Assert-Rig (Wait-RigUntil { Start-Sleep -Milliseconds 900; (Get-Count $follower 'Big') -eq $big + 3 } 90) "$($follower.Name): the $big tracks arrived"
        Start-Sleep -Seconds 1
        $watch = $watches[$follower.Name]
        $said = $watch.Stop()
        $words = @($said | ForEach-Object { Get-Sync ([pscustomobject]@{ Description = $_ }) } | Select-Object -Unique)
        foreach ($line in ($said | Select-Object -First 12)) { Note "$($follower.Name): the row said '$line'" }
        Assert-Rig ($words -ccontains $sync.Updating) "$($follower.Name): the column said '$($sync.Updating)' while they were on their way ($($words -join ', ') in $($watch.Looks) looks)"
        Test-Column $follower.Name 'once they are here' $panels[$follower.Name] @{ Big = $sync.Synced }
    }

    Write-Rig '---- the leader closes'
    $panel = Open-Panel $leader
    Assert-Why $leader $panel 'Same' $say.WhyShared
    Close-Panel $leader
    Close-Rigs @($leader)
    foreach ($follower in $followers) {
        Assert-Why $follower $panels[$follower.Name] 'Same' $say.WhyOffline
        Close-Panel $follower
    }
    Close-Rigs $followers
} catch {
    Assert-Rig $false "panel stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'panel-stopped.png')
} finally {
    Complete-RigRun $Out
}

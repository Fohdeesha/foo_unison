#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

function Get-Page($rig) {
    $id = [uint32]$rig.Process.Id
    return [pscustomobject]@{
        Checked = [RigWindows]::ControlChecked($id, $titlePage, $idAutosave)
        CanToggle = [RigWindows]::ControlEnabled($id, $titlePage, $idAutosave)
        Delay = [RigWindows]::ControlText($id, $titlePage, $idDelay)
        CanEditDelay = [RigWindows]::ControlEnabled($id, $titlePage, $idDelay)
        Fallback = [RigWindows]::ControlText($id, $titlePage, $idFallback)
        Status = [RigWindows]::ControlText($id, $titlePage, $idAutosaveStatus)
    }
}

function Set-Page($rig, [bool]$enabled, [string]$delay, [string]$fallback) {
    $id = [uint32]$rig.Process.Id
    $done = [RigWindows]::SetChecked($id, $titlePage, $idAutosave, $true)
    $done = [RigWindows]::SetControlText($id, $titlePage, $idDelay, $delay) -and $done
    $done = [RigWindows]::SetControlText($id, $titlePage, $idFallback, $fallback) -and $done
    if (-not $enabled) { $done = [RigWindows]::SetChecked($id, $titlePage, $idAutosave, $false) -and $done }
    return $done
}

function Wait-ProfileChange($rig, $before, [int]$timeoutSeconds) {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while ($watch.Elapsed.TotalSeconds -lt $timeoutSeconds) {
        Start-Sleep -Milliseconds 500
        $changed = Compare-ProfileState $before (Get-RigProfileState $rig)
        if ($changed.Count -gt 0) { return [pscustomobject]@{ Seconds = [math]::Round($watch.Elapsed.TotalSeconds, 1); Files = $changed } }
    }
    return $null
}

function New-TestPlaylist($rig, [string]$name, [int]$count) {
    [void](Add-Playlist $rig $name @(0..($count - 1) | ForEach-Object { "file://D:\Music\Autosave Test\$name $_.flac" }))
}

try {
    Write-Rig '---- autosave-1.6.20-x86'
    $rig = New-Instance 'autosave-1.6.20-x86' '1.6.20'

    Assert-Rig (Open-UnisonPage $rig) 'the Unison page opens in Preferences'
    Start-Sleep -Milliseconds 500
    Write-RigWindows $rig 'preferences page'
    Save-RigScreenshot (Join-Path $Out 'page-1.6.20-defaults.png')
    $page = Get-Page $rig
    Assert-Rig ($page.Checked -eq 1 -and $page.Delay -eq '5' -and $page.Fallback -eq '60') "defaults shown: on, 5, 60 (checked $($page.Checked), '$($page.Delay)', '$($page.Fallback)')"
    Assert-Rig ($page.Status -eq $say.AutosaveNothing) "status before any save: '$($page.Status)'"

    Assert-Rig (Set-Page $rig $true '1' '0') 'set to on, 1 minute, no fallback'
    Assert-Rig (Push-RigApply $rig) 'Apply pressed'
    $page = Get-Page $rig
    Assert-Rig ($page.Delay -eq '1' -and $page.Fallback -eq '0') 'the page keeps the applied values'
    Assert-Rig (Close-UnisonPage $rig) 'page closed'

    Start-Sleep -Seconds 2
    $before = Get-RigProfileState $rig
    $idle = Wait-ProfileChange $rig $before 20
    Assert-Rig ($null -eq $idle) "nothing is written while nothing changes (20 s)$(if ($idle) { ': ' + ($idle.Files -join ', ') })"

    New-TestPlaylist $rig 'autosave-test' 3
    $saved = Wait-ProfileChange $rig $before 100
    Assert-Rig ($null -ne $saved) 'a save follows the playlist change'
    if ($saved) {
        Note "save seen $($saved.Seconds) s after the change; files: $($saved.Files -join ', ')"
        Assert-Rig ($saved.Seconds -ge 57 -and $saved.Seconds -le 66) "the save came one minute after the change ($($saved.Seconds) s)"
        Assert-Rig (@($saved.Files | Where-Object { $_ -like 'playlists-v1.4\*' }).Count -gt 0) 'playlist files were written'
    }
    Start-Sleep -Seconds 2
    $before = Get-RigProfileState $rig
    New-TestPlaylist $rig 'Selection' 2
    $created = Wait-ProfileChange $rig $before 100
    Assert-Rig ($null -ne $created -and $created.Seconds -ge 57 -and $created.Seconds -le 66) "creating a playlist named on the never-sync list counts as a change ($(if ($created) { $created.Seconds }) s)"
    Start-Sleep -Seconds 2
    $before = Get-RigProfileState $rig
    $selection = Get-List $rig 'Selection'
    Add-Items $rig $selection.Index @('file://D:\Music\Autosave Test\clicked 1.flac', 'file://D:\Music\Autosave Test\clicked 2.flac')
    [void](Invoke-Driver $rig 'removeitems' @("$($selection.Index)", '0', '1'))
    $quiet = Wait-ProfileChange $rig $before 80
    Assert-Rig ($null -eq $quiet) "tracks added to and removed from Selection do not start the autosave delay (80 s)$(if ($quiet) { ': ' + ($quiet.Files -join ', ') })"
    Assert-Rig (Open-UnisonPage $rig) 'page opens again'
    Start-Sleep -Milliseconds 2500
    $page = Get-Page $rig
    Assert-Rig ($page.Status -like $say.AutosaveSaved) "status after the save: '$($page.Status)'"
    Save-RigScreenshot (Join-Path $Out 'page-1.6.20-after-save.png')
    Assert-Rig (Close-UnisonPage $rig) 'page closed'

    Assert-Rig ((Restart-Killed $rig) -ge 0) 'restarted after a kill'
    $kept = Get-List $rig 'autosave-test'
    Assert-Rig ($null -ne $kept -and $kept.Count -eq 3) 'after the kill foobar2000 still has the playlist and its 3 entries'

    Assert-Rig (Open-UnisonPage $rig) 'page opens after the restart'
    $page = Get-Page $rig
    Assert-Rig ($page.Checked -eq 1 -and $page.Delay -eq '1' -and $page.Fallback -eq '0') "settings applied before the kill were kept (checked $($page.Checked), '$($page.Delay)', '$($page.Fallback)')"
    Assert-Rig (Set-Page $rig $false '1' '0') 'autosave switched off'
    Assert-Rig (Push-RigApply $rig) 'Apply pressed'
    $page = Get-Page $rig
    Assert-Rig ($page.Status -like $say.Off -and -not $page.CanEditDelay) "status when off: '$($page.Status)'"
    Assert-Rig (Close-UnisonPage $rig) 'page closed'
    Start-Sleep -Seconds 2
    $before = Get-RigProfileState $rig
    New-TestPlaylist $rig 'lost-test' 2
    $unexpected = Wait-ProfileChange $rig $before 80
    Assert-Rig ($null -eq $unexpected) "with autosave off nothing is written for 80 s after a change$(if ($unexpected) { ': ' + ($unexpected.Files -join ', ') })"
    Assert-Rig ((Restart-Killed $rig) -ge 0) 'restarted after a second kill'
    Assert-Rig ($null -eq (Get-List $rig 'lost-test')) 'with autosave off the kill loses the new playlist'
    Assert-Rig ($null -ne (Get-List $rig 'autosave-test')) 'the playlist saved earlier is still there'
    $startedAt = Get-Date

    Assert-Rig (Open-UnisonPage $rig) 'page opens'
    $page = Get-Page $rig
    Assert-Rig ($page.Checked -eq 0 -and $page.Delay -eq '1' -and $page.Fallback -eq '0') "Apply saved the settings before the second kill (checked $($page.Checked), '$($page.Delay)', '$($page.Fallback)')"
    Assert-Rig (Set-Page $rig $true '1' '2') 'set to on, 1 minute, fallback 2 minutes'
    Assert-Rig (Push-RigApply $rig) 'Apply pressed'
    Assert-Rig (Close-UnisonPage $rig) 'page closed'
    Start-Sleep -Seconds 1
    $before = Get-RigProfileState $rig
    $fallback = Wait-ProfileChange $rig $before 150
    Assert-Rig ($null -ne $fallback) 'the fallback save happens without any change'
    if ($fallback) {
        $sinceStart = [math]::Round(((Get-Date) - $startedAt).TotalSeconds, 1)
        Note "first fallback save $sinceStart s after the start; files: $($fallback.Files -join ', ')"
        Assert-Rig ($sinceStart -ge 115 -and $sinceStart -le 130) "it came two minutes after the start ($sinceStart s)"
        Start-Sleep -Seconds 1
        $before = Get-RigProfileState $rig
        $second = Wait-ProfileChange $rig $before 150
        Assert-Rig ($null -ne $second -and $second.Seconds -ge 113 -and $second.Seconds -le 125) "the next one follows two minutes later ($(if ($second) { $second.Seconds }) s)"
    }

    $stopped = Stop-Rig $rig
    Assert-Rig $stopped.Clean "closed with exit code $($stopped.ExitCode)"
    Assert-Rig ((Start-Rig $rig) -ge 0) 'started again'
    Assert-Rig (Open-UnisonPage $rig) 'page opens'
    $page = Get-Page $rig
    Assert-Rig ($page.Checked -eq 1 -and $page.Delay -eq '1' -and $page.Fallback -eq '2') "settings survive a normal restart (checked $($page.Checked), '$($page.Delay)', '$($page.Fallback)')"

    Assert-Rig (Set-Page $rig $true '0' '9999') 'typed 0 and 9999'
    Assert-Rig (Push-RigApply $rig) 'Apply pressed'
    $page = Get-Page $rig
    Assert-Rig ($page.Delay -eq '1' -and $page.Fallback -eq '1440') "out-of-range values are corrected on Apply ('$($page.Delay)', '$($page.Fallback)')"
    Assert-Rig (Set-Page $rig $true '' '') 'cleared both boxes'
    Assert-Rig (Push-RigApply $rig) 'Apply pressed'
    $page = Get-Page $rig
    Assert-Rig ($page.Delay -eq '5' -and $page.Fallback -eq '60') "empty boxes take the defaults on Apply ('$($page.Delay)', '$($page.Fallback)')"
    Assert-Rig (Set-Page $rig $true '3' '7') 'typed 3 and 7'
    Assert-Rig (Push-RigApply $rig) 'Apply pressed'
    Assert-Rig (Invoke-RigButton $rig $titlePage 'Reset page') 'Reset page pressed'
    Start-Sleep -Milliseconds 400
    $page = Get-Page $rig
    Assert-Rig ($page.Checked -eq 1 -and $page.Delay -eq '5' -and $page.Fallback -eq '60') "Reset page shows the defaults ('$($page.Delay)', '$($page.Fallback)')"
    Assert-Rig (Push-RigApply $rig) 'Apply pressed'
    Assert-Rig (Close-UnisonPage $rig) 'page closed'
    $stopped = Stop-Rig $rig
    Assert-Rig $stopped.Clean "closed with exit code $($stopped.ExitCode)"
    Assert-Rig ((Start-Rig $rig) -ge 0) 'started once more'
    Assert-Rig (Open-UnisonPage $rig) 'page opens'
    $page = Get-Page $rig
    Assert-Rig ($page.Checked -eq 1 -and $page.Delay -eq '5' -and $page.Fallback -eq '60') "the defaults were stored ('$($page.Delay)', '$($page.Fallback)')"
    Assert-Rig (Close-UnisonPage $rig) 'page closed'
    $stopped = Stop-Rig $rig
    Assert-Rig $stopped.Clean "closed with exit code $($stopped.ExitCode)"
    Assert-NoCrash $rig

    foreach ($build in '2.26.3-x86', '2.26.3-x64') {
        Write-Rig "---- autosave-$build"
        $rig = New-Instance "autosave-$build" $build
        Assert-Rig (Open-UnisonPage $rig) 'the Unison page opens in Preferences'
        Start-Sleep -Milliseconds 500
        Save-RigScreenshot (Join-Path $Out "page-autosave-$build.png")
        $page = Get-Page $rig
        $shown = @($idAutosave, $idDelay, $idFallback, $idAutosaveStatus | Where-Object { [RigWindows]::FindControl([uint32]$rig.Process.Id, $titlePage, $_) -ne [IntPtr]::Zero })
        Assert-Rig ($shown.Count -eq 0) "the page does not show the part for foobar2000 1.x on 2.x ($($shown -join ', '))"
        Assert-Rig (-not $page.CanToggle -and -not $page.CanEditDelay) 'and its controls cannot be used'
        Assert-Rig (Close-UnisonPage $rig) 'page closed'
        Close-Rigs @($rig)
    }
} catch {
    Assert-Rig $false "scenario stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'stopped.png')
} finally {
    Complete-RigRun $Out
}

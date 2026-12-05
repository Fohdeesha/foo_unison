#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$pageGuid = '478E4C81-075A-4232-808A-20D3DB2FA4D7'
$window = 'Preferences'
$idEnabled = 1001
$idDelay = 1003
$idFallback = 1005
$idStatus = 1006

function Note($text) { Write-Rig "note: $text" }

function Wait-Until {
    param([scriptblock]$Condition, [int]$TimeoutSeconds = 10)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while ($watch.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        if (& $Condition) { return $true }
        Start-Sleep -Milliseconds 100
    }
    return $false
}

function Open-Page($rig) {
    [void](Invoke-Driver $rig 'preferences' @($pageGuid))
    $id = [uint32]$rig.Process.Id
    return (Wait-Until { [RigWindows]::FindControl($id, $window, $idEnabled) -ne [IntPtr]::Zero })
}

function Get-Page($rig) {
    $id = [uint32]$rig.Process.Id
    return [pscustomobject]@{
        Checked = [RigWindows]::ControlChecked($id, $window, $idEnabled)
        CanToggle = [RigWindows]::ControlEnabled($id, $window, $idEnabled)
        Delay = [RigWindows]::ControlText($id, $window, $idDelay)
        CanEditDelay = [RigWindows]::ControlEnabled($id, $window, $idDelay)
        Fallback = [RigWindows]::ControlText($id, $window, $idFallback)
        Status = [RigWindows]::ControlText($id, $window, $idStatus)
    }
}

function Set-Page($rig, [bool]$enabled, [string]$delay, [string]$fallback) {
    $id = [uint32]$rig.Process.Id
    $done = [RigWindows]::SetChecked($id, $window, $idEnabled, $true)
    $done = [RigWindows]::SetControlText($id, $window, $idDelay, $delay) -and $done
    $done = [RigWindows]::SetControlText($id, $window, $idFallback, $fallback) -and $done
    if (-not $enabled) { $done = [RigWindows]::SetChecked($id, $window, $idEnabled, $false) -and $done }
    return $done
}

function Push-Apply($rig) {
    $pressed = Wait-Until { Invoke-RigButton $rig $window 'Apply' } 5
    Start-Sleep -Milliseconds 400
    return $pressed
}

function Close-Page($rig) {
    [void](Invoke-RigButton $rig $window 'Cancel')
    $id = [uint32]$rig.Process.Id
    return (Wait-Until { [RigWindows]::FindWindow($id, $window) -eq [IntPtr]::Zero } 5)
}

function Get-ProfileState($rig) {
    $state = @{}
    Get-ChildItem $rig.Profile -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notlike '*\unison-testdriver\*' -and $_.Name -ne 'running' } | ForEach-Object {
        $state[$_.FullName.Substring($rig.Profile.Length + 1)] = "$($_.Length)|$($_.LastWriteTimeUtc.Ticks)"
    }
    return $state
}

function Compare-ProfileState($before, $after) {
    $changed = @()
    foreach ($key in $after.Keys) { if (-not $before.ContainsKey($key) -or $before[$key] -ne $after[$key]) { $changed += $key } }
    foreach ($key in $before.Keys) { if (-not $after.ContainsKey($key)) { $changed += "$key (gone)" } }
    return ,@($changed | Sort-Object)
}

function Wait-ProfileChange($rig, $before, [int]$timeoutSeconds) {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while ($watch.Elapsed.TotalSeconds -lt $timeoutSeconds) {
        Start-Sleep -Milliseconds 500
        $changed = Compare-ProfileState $before (Get-ProfileState $rig)
        if ($changed.Count -gt 0) { return [pscustomobject]@{ Seconds = [math]::Round($watch.Elapsed.TotalSeconds, 1); Files = $changed } }
    }
    return $null
}

function Find-Playlist($rig, $name) {
    foreach ($line in (Invoke-Driver $rig 'list')) {
        $parts = $line -split "`t"
        if ($parts[0] -eq 'P' -and $parts[2] -eq $name) { return [pscustomobject]@{ Index = [int]$parts[1]; Count = [int]$parts[3] } }
    }
    return $null
}

function New-TestPlaylist($rig, $name, $count) {
    $index = (Invoke-Driver $rig 'create' @($name))[0]
    $entries = for ($i = 0; $i -lt $count; $i++) { "0`tfile://D:\Music\Autosave Test\$name $i.flac" }
    [void](Invoke-Driver $rig 'additems' (@($index, 'end') + $entries))
}

function Restart-AfterKill($rig) {
    Stop-RigHard $rig
    Start-Sleep -Milliseconds 500
    return (Start-Rig $rig)
}

try {
    $cache = Join-Path $root 'cache'
    $rigRoot = Join-Path $root 'rigs'
    $bin = Join-Path $root 'build\bin'

    Write-Rig '---- autosave-1.6.20-x86'
    $rig = New-Rig -Root $rigRoot -Name 'autosave-1.6.20-x86' -Installer (Join-Path $cache 'foobar2000_v1.6.20.exe') -Platform 'Win32'
    Add-RigComponent $rig (Join-Path $bin 'Win32\foo_unison_testdriver.dll')
    Add-RigComponent $rig (Join-Path $bin 'Win32\foo_unison.dll')
    Assert-Rig ((Start-Rig $rig) -ge 0) 'started'
    Assert-Rig (Close-RigFirstRunDialog $rig) 'closed the first-run appearance dialog'

    Assert-Rig (Open-Page $rig) 'the Unison page opens in Preferences'
    Start-Sleep -Milliseconds 500
    Write-RigWindows $rig 'preferences page'
    Save-RigScreenshot (Join-Path $Out 'page-1.6.20-defaults.png')
    $page = Get-Page $rig
    Assert-Rig ($page.Checked -eq 1 -and $page.Delay -eq '5' -and $page.Fallback -eq '60') "defaults shown: on, 5, 60 (checked $($page.Checked), '$($page.Delay)', '$($page.Fallback)')"
    Assert-Rig ($page.Status -eq 'Nothing saved yet since foobar2000 started.') "status before any save: '$($page.Status)'"

    Assert-Rig (Set-Page $rig $true '1' '0') 'set to on, 1 minute, no fallback'
    Assert-Rig (Push-Apply $rig) 'Apply pressed'
    $page = Get-Page $rig
    Assert-Rig ($page.Delay -eq '1' -and $page.Fallback -eq '0') 'the page keeps the applied values'
    Assert-Rig (Close-Page $rig) 'page closed'

    Start-Sleep -Seconds 2
    $before = Get-ProfileState $rig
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
    $before = Get-ProfileState $rig
    New-TestPlaylist $rig 'Selection' 2
    $created = Wait-ProfileChange $rig $before 100
    Assert-Rig ($null -ne $created -and $created.Seconds -ge 57 -and $created.Seconds -le 66) "creating a playlist named on the never-sync list counts as a change ($(if ($created) { $created.Seconds }) s)"
    Start-Sleep -Seconds 2
    $before = Get-ProfileState $rig
    $selection = Find-Playlist $rig 'Selection'
    [void](Invoke-Driver $rig 'additems' @("$($selection.Index)", 'end', "0`tfile://D:\Music\Autosave Test\clicked 1.flac", "0`tfile://D:\Music\Autosave Test\clicked 2.flac"))
    [void](Invoke-Driver $rig 'removeitems' @("$($selection.Index)", '0', '1'))
    $quiet = Wait-ProfileChange $rig $before 80
    Assert-Rig ($null -eq $quiet) "tracks added to and removed from Selection do not start the autosave delay (80 s)$(if ($quiet) { ': ' + ($quiet.Files -join ', ') })"
    Assert-Rig (Open-Page $rig) 'page opens again'
    Start-Sleep -Milliseconds 2500
    $page = Get-Page $rig
    Assert-Rig ($page.Status -like 'Last saved at *') "status after the save: '$($page.Status)'"
    Save-RigScreenshot (Join-Path $Out 'page-1.6.20-after-save.png')
    Assert-Rig (Close-Page $rig) 'page closed'

    Assert-Rig ((Restart-AfterKill $rig) -ge 0) 'restarted after a kill'
    $kept = Find-Playlist $rig 'autosave-test'
    Assert-Rig ($null -ne $kept -and $kept.Count -eq 3) 'after the kill foobar2000 still has the playlist and its 3 entries'

    Assert-Rig (Open-Page $rig) 'page opens after the restart'
    $page = Get-Page $rig
    Assert-Rig ($page.Checked -eq 1 -and $page.Delay -eq '1' -and $page.Fallback -eq '0') "settings applied before the kill were kept (checked $($page.Checked), '$($page.Delay)', '$($page.Fallback)')"
    Assert-Rig (Set-Page $rig $false '1' '0') 'autosave switched off'
    Assert-Rig (Push-Apply $rig) 'Apply pressed'
    $page = Get-Page $rig
    Assert-Rig ($page.Status -like 'Off.*' -and -not $page.CanEditDelay) "status when off: '$($page.Status)'"
    Assert-Rig (Close-Page $rig) 'page closed'
    Start-Sleep -Seconds 2
    $before = Get-ProfileState $rig
    New-TestPlaylist $rig 'lost-test' 2
    $unexpected = Wait-ProfileChange $rig $before 80
    Assert-Rig ($null -eq $unexpected) "with autosave off nothing is written for 80 s after a change$(if ($unexpected) { ': ' + ($unexpected.Files -join ', ') })"
    Assert-Rig ((Restart-AfterKill $rig) -ge 0) 'restarted after a second kill'
    Assert-Rig ($null -eq (Find-Playlist $rig 'lost-test')) 'with autosave off the kill loses the new playlist'
    Assert-Rig ($null -ne (Find-Playlist $rig 'autosave-test')) 'the playlist saved earlier is still there'
    $startedAt = Get-Date

    Assert-Rig (Open-Page $rig) 'page opens'
    $page = Get-Page $rig
    Assert-Rig ($page.Checked -eq 0 -and $page.Delay -eq '1' -and $page.Fallback -eq '0') "Apply saved the settings before the second kill (checked $($page.Checked), '$($page.Delay)', '$($page.Fallback)')"
    Assert-Rig (Set-Page $rig $true '1' '2') 'set to on, 1 minute, fallback 2 minutes'
    Assert-Rig (Push-Apply $rig) 'Apply pressed'
    Assert-Rig (Close-Page $rig) 'page closed'
    Start-Sleep -Seconds 1
    $before = Get-ProfileState $rig
    $fallback = Wait-ProfileChange $rig $before 150
    Assert-Rig ($null -ne $fallback) 'the fallback save happens without any change'
    if ($fallback) {
        $sinceStart = [math]::Round(((Get-Date) - $startedAt).TotalSeconds, 1)
        Note "first fallback save $sinceStart s after the start; files: $($fallback.Files -join ', ')"
        Assert-Rig ($sinceStart -ge 115 -and $sinceStart -le 130) "it came two minutes after the start ($sinceStart s)"
        Start-Sleep -Seconds 1
        $before = Get-ProfileState $rig
        $second = Wait-ProfileChange $rig $before 150
        Assert-Rig ($null -ne $second -and $second.Seconds -ge 113 -and $second.Seconds -le 125) "the next one follows two minutes later ($(if ($second) { $second.Seconds }) s)"
    }

    $stopped = Stop-Rig $rig
    Assert-Rig $stopped.Clean "closed with exit code $($stopped.ExitCode)"
    Assert-Rig ((Start-Rig $rig) -ge 0) 'started again'
    Assert-Rig (Open-Page $rig) 'page opens'
    $page = Get-Page $rig
    Assert-Rig ($page.Checked -eq 1 -and $page.Delay -eq '1' -and $page.Fallback -eq '2') "settings survive a normal restart (checked $($page.Checked), '$($page.Delay)', '$($page.Fallback)')"

    Assert-Rig (Set-Page $rig $true '0' '9999') 'typed 0 and 9999'
    Assert-Rig (Push-Apply $rig) 'Apply pressed'
    $page = Get-Page $rig
    Assert-Rig ($page.Delay -eq '1' -and $page.Fallback -eq '1440') "out-of-range values are corrected on Apply ('$($page.Delay)', '$($page.Fallback)')"
    Assert-Rig (Set-Page $rig $true '' '') 'cleared both boxes'
    Assert-Rig (Push-Apply $rig) 'Apply pressed'
    $page = Get-Page $rig
    Assert-Rig ($page.Delay -eq '1' -and $page.Fallback -eq '0') "empty boxes become 1 and 0 ('$($page.Delay)', '$($page.Fallback)')"
    Assert-Rig (Invoke-RigButton $rig $window 'Reset page') 'Reset page pressed'
    Start-Sleep -Milliseconds 400
    $page = Get-Page $rig
    Assert-Rig ($page.Checked -eq 1 -and $page.Delay -eq '5' -and $page.Fallback -eq '60') "Reset page shows the defaults ('$($page.Delay)', '$($page.Fallback)')"
    Assert-Rig (Push-Apply $rig) 'Apply pressed'
    Assert-Rig (Close-Page $rig) 'page closed'
    $stopped = Stop-Rig $rig
    Assert-Rig $stopped.Clean "closed with exit code $($stopped.ExitCode)"
    Assert-Rig ((Start-Rig $rig) -ge 0) 'started once more'
    Assert-Rig (Open-Page $rig) 'page opens'
    $page = Get-Page $rig
    Assert-Rig ($page.Checked -eq 1 -and $page.Delay -eq '5' -and $page.Fallback -eq '60') "the defaults were stored ('$($page.Delay)', '$($page.Fallback)')"
    Assert-Rig (Close-Page $rig) 'page closed'
    $stopped = Stop-Rig $rig
    Assert-Rig $stopped.Clean "closed with exit code $($stopped.ExitCode)"
    $crashes = Get-RigCrashReports $rig
    Assert-Rig ($crashes.Count -eq 0) "no crash report ($($crashes.Count))"
    foreach ($crash in $crashes) { Copy-Item $crash.FullName (Join-Path $Out "$($rig.Name)-$($crash.Name)") }

    foreach ($definition in @(
            @{ name = 'autosave-2.26.3-x86'; installer = 'foobar2000_v2.26.3.exe'; platform = 'Win32' },
            @{ name = 'autosave-2.26.3-x64'; installer = 'foobar2000-x64_v2.26.3.exe'; platform = 'x64' })) {
        Write-Rig "---- $($definition.name)"
        $rig = New-Rig -Root $rigRoot -Name $definition.name -Installer (Join-Path $cache $definition.installer) -Platform $definition.platform
        Add-RigComponent $rig (Join-Path $bin "$($definition.platform)\foo_unison_testdriver.dll")
        Add-RigComponent $rig (Join-Path $bin "$($definition.platform)\foo_unison.dll")
        Assert-Rig ((Start-Rig $rig) -ge 0) 'started'
        Assert-Rig (Close-RigFirstRunDialog $rig) 'closed the first-run appearance dialog'
        Assert-Rig (Open-Page $rig) 'the Unison page opens in Preferences'
        Start-Sleep -Milliseconds 500
        Save-RigScreenshot (Join-Path $Out "page-$($definition.name).png")
        $page = Get-Page $rig
        Assert-Rig ($page.Status -like 'Not used here*') "status on 2.x: '$($page.Status)'"
        Assert-Rig (-not $page.CanToggle -and -not $page.CanEditDelay) 'the controls are greyed on 2.x'
        Assert-Rig (Close-Page $rig) 'page closed'
        $stopped = Stop-Rig $rig
        Assert-Rig $stopped.Clean "closed with exit code $($stopped.ExitCode)"
        $crashes = Get-RigCrashReports $rig
        Assert-Rig ($crashes.Count -eq 0) "no crash report ($($crashes.Count))"
    }
} catch {
    Assert-Rig $false "scenario stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'stopped.png')
} finally {
    Complete-RigRun $Out
}

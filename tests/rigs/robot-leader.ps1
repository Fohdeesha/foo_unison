#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [Parameter(Mandatory = $true)][string]$Package,
    [Parameter(Mandatory = $true)][string]$Driver,
    [Parameter(Mandatory = $true)][string]$Version,
    [string]$Install = 'C:\Program Files (x86)\foobar2000',
    [int]$Port = 47816,
    [int]$Followers = 3
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$idRole = 1101
$idPort = 1103
$idStatus = 1106
$profileDir = Join-Path $env:APPDATA 'foobar2000'

function Note($text) { Write-Rig "note: $text" }

function Wait-Until {
    param([scriptblock]$Condition, [double]$TimeoutSeconds = 15)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while ($watch.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        if (& $Condition) { return $true }
        Start-Sleep -Milliseconds 250
    }
    return $false
}

function Read-Lists([string[]]$lines) {
    $lists = New-Object System.Collections.Generic.List[object]
    $current = $null
    foreach ($line in $lines) {
        if ($line.StartsWith("P`t")) {
            $parts = $line -split "`t"
            $current = [pscustomobject]@{ Name = $parts[2]; Count = [int]$parts[3]; Entries = New-Object System.Collections.Generic.List[string] }
            $lists.Add($current)
        } elseif ($line.StartsWith("E`t") -and $current) {
            $current.Entries.Add($line)
        }
    }
    return , $lists.ToArray()
}

function Get-Lists($rig) {
    $lines = Invoke-Driver $rig 'dump' @() 120
    return , (Read-Lists $lines)
}

function Get-Signature($lists) {
    return (@($lists | ForEach-Object { $_.Name + "`n" + ($_.Entries -join "`n") }) -join "`n--`n")
}

$rig = [pscustomobject]@{
    Name = 'robot-production'
    Dir = $Install
    Exe = Join-Path $Install 'foobar2000.exe'
    Profile = $profileDir
    Driver = Join-Path $profileDir 'unison-testdriver'
    Platform = 'Win32'
    Process = $null
    Counter = 0
}

try {
    Assert-Rig (Test-Path $rig.Exe) "the installed foobar2000 is at $($rig.Exe)"
    if (Get-Process foobar2000 -ErrorAction SilentlyContinue) { throw 'foobar2000 is running, so nothing is installed' }
    $driverFolder = Join-Path $profileDir 'user-components\foo_unison_testdriver'
    New-Item -ItemType Directory -Force $driverFolder | Out-Null
    Copy-Item $Driver (Join-Path $driverFolder 'foo_unison_testdriver.dll') -Force

    Write-Rig '---- installing the package through foobar2000''s own component installer'
    $first = Start-Process $rig.Exe -ArgumentList '/addcomponent', "`"$Package`"" -WorkingDirectory $rig.Dir -PassThru
    $firstId = $first.Id
    $installer = Wait-Until { @(Get-Process foobar2000 -ErrorAction SilentlyContinue).Count -gt 0 -and [RigWindows]::FindAnyWindow('foobar2000 Component Installer') -ne [IntPtr]::Zero } 40
    Assert-Rig $installer 'foobar2000 asked whether to install the component'
    Save-RigScreenshot (Join-Path $Out 'leader-1-installer.png')
    Assert-Rig ([RigWindows]::ClickAnyButton('foobar2000 Component Installer', 'Yes')) 'answered Yes'
    $applied = Wait-Until { [RigWindows]::ClickAnyButton('Preferences: Components', 'Apply') } 20
    Assert-Rig $applied 'the Components page offered Apply, pressed'
    Start-Sleep -Seconds 1
    Save-RigScreenshot (Join-Path $Out 'leader-2-applied.png')
    foreach ($title in @('Restart', 'foobar2000')) {
        if ([RigWindows]::ClickAnyButton($title, 'OK') -or [RigWindows]::ClickAnyButton($title, 'Yes')) { Note "restart prompt '$title' confirmed" }
    }
    $ready = Join-Path $rig.Driver 'ready'
    $restarted = Wait-Until {
        if (-not (Test-Path $ready)) { return $false }
        $text = ''
        try { $text = [IO.File]::ReadAllText($ready).Trim() } catch { return $false }
        return ($text -ne '' -and $text -ne "$firstId" -and $null -ne (Get-Process -Id ([int]$text) -ErrorAction SilentlyContinue))
    } 60
    Assert-Rig $restarted "foobar2000 restarted with the component and the test driver (first process $firstId)"
    if (-not $restarted) { throw 'foobar2000 did not come back after installing the component' }
    $rig.Process = Get-Process -Id ([int][IO.File]::ReadAllText($ready).Trim())
    $null = $rig.Process.Handle
    Start-Sleep -Seconds 2
    $components = Invoke-Driver $rig 'components'
    $mine = @($components | Where-Object { $_ -like "foo_unison`t*" })
    Note "component: $($mine -join ' ' -replace "`t", ' ')"
    Assert-Rig ($mine.Count -eq 1 -and $mine[0] -ceq "foo_unison`tUnison`t$Version") "foobar2000 lists Unison $Version"
    foreach ($line in (Invoke-Driver $rig 'info')) { Note "info: $($line -replace "`t", ' ')" }

    $before = Get-Lists $rig
    $entryCount = 0
    foreach ($list in $before) { $entryCount += $list.Count }
    Note "this foobar2000 holds $($before.Count) playlists with $entryCount entries"
    [IO.File]::WriteAllText((Join-Path $Out 'leader-before.txt'), (Get-Signature $before), (New-Object Text.UTF8Encoding $false))
    [IO.File]::WriteAllLines((Join-Path $Out 'leader-names.txt'), [string[]]@($before | ForEach-Object { $_.Name }), (New-Object Text.UTF8Encoding $false))

    Write-Rig '---- Leader'
    Assert-Rig (Open-UnisonPage $rig) 'the Unison page opens'
    [void](Invoke-Driver $rig 'stall' @('start'))
    Assert-Rig ((Set-PageChoice $rig $idRole 1) -and (Set-PageText $rig $idPort "$Port") -and (Push-RigApply $rig)) 'Leader applied'
    Assert-Rig (Wait-Until { (Get-PageText $rig $idStatus) -like "Listening on port $Port.*" } 20) "listening: '$(Get-PageText $rig $idStatus)'"
    Save-RigScreenshot (Join-Path $Out 'leader-3-page.png')
    $joined = Wait-Until { (Get-PageText $rig $idStatus) -like "*Followers connected: $Followers*" } 240
    Note "page: $(Get-PageText $rig $idStatus)"
    Assert-Rig $joined "$Followers followers connected"
    Start-Sleep -Seconds 20
    $first = (Invoke-Driver $rig 'stall' @('read'))[0] -replace "`t", ' '
    Note "longest pause of the main thread from Apply through the followers' first syncs: $first"
    Assert-Rig (Close-UnisonPage $rig) 'the page closes'
    [void](Invoke-Driver $rig 'stall' @('start'))
    Start-Sleep -Seconds 40

    Write-Rig '---- a test playlist made, changed, renamed and deleted here'
    $index = (Invoke-Driver $rig 'create' @('Unison test'))[0]
    [void](Invoke-Driver $rig 'additems' @("$index", 'end', "0`tfile://D:\Music\Unison test\01.flac", "0`tfile://D:\Music\Unison test\02.flac", "0`tfile://D:\Music\Unison test\03.flac"))
    Note 'made Unison test with 3 tracks'
    Start-Sleep -Seconds 30
    [void](Invoke-Driver $rig 'additems' @("$index", 'end', "0`tfile://D:\Music\Unison test\04.flac"))
    Note 'appended track 04'
    Start-Sleep -Seconds 30
    [void](Invoke-Driver $rig 'rename' @("$index", 'Unison test renamed'))
    Note 'renamed it'
    Start-Sleep -Seconds 30
    [void](Invoke-Driver $rig 'remove' @("$index"))
    Note 'deleted it'
    Start-Sleep -Seconds 40

    $stall = (Invoke-Driver $rig 'stall' @('stop'))[0] -replace "`t", ' '
    Note "longest pause of the main thread while the test playlist was made, changed, renamed and deleted: $stall"
    $after = Get-Lists $rig
    $same = (Get-Signature $after) -ceq (Get-Signature $before)
    Assert-Rig $same 'every playlist of this foobar2000 is exactly as before (names, order, entries)'
    if (-not $same) { [IO.File]::WriteAllText((Join-Path $Out 'leader-after.txt'), (Get-Signature $after), (New-Object Text.UTF8Encoding $false)) }
    foreach ($line in (Invoke-Driver $rig 'console' @())) { if ($line -match 'Unison') { Note "console: $line" } }

    Assert-Rig (Open-UnisonPage $rig) 'the page opens again'
    Assert-Rig ((Set-PageChoice $rig $idRole 0) -and (Push-RigApply $rig)) 'Off applied'
    Assert-Rig (Close-UnisonPage $rig) 'the page closes'
    $stopped = Stop-Rig $rig
    Assert-Rig $stopped.Clean "foobar2000 closes cleanly ($($stopped.Milliseconds) ms)"
} catch {
    Assert-Rig $false "robot leader stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'leader-stopped.png')
    if ($rig.Process -and -not $rig.Process.HasExited) { [void](Stop-Rig $rig) }
} finally {
    Complete-RigRun $Out
}

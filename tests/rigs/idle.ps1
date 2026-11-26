#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [int]$Minutes = 62
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

function Note($text) { Write-Rig "note: $text" }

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

try {
    $cache = Join-Path $root 'cache'
    $rigRoot = Join-Path $root 'rigs'
    $bin = Join-Path $root 'build\bin'

    $definitions = @(
        @{ name = 'idle-1.6.20-with'; installer = 'foobar2000_v1.6.20.exe'; platform = 'Win32'; component = $true },
        @{ name = 'idle-1.6.20-without'; installer = 'foobar2000_v1.6.20.exe'; platform = 'Win32'; component = $false },
        @{ name = 'idle-2.26.3-x64-with'; installer = 'foobar2000-x64_v2.26.3.exe'; platform = 'x64'; component = $true },
        @{ name = 'idle-2.26.3-x64-without'; installer = 'foobar2000-x64_v2.26.3.exe'; platform = 'x64'; component = $false }
    )
    $rigs = @()
    foreach ($definition in $definitions) {
        $rig = New-Rig -Root $rigRoot -Name $definition.name -Installer (Join-Path $cache $definition.installer) -Platform $definition.platform
        Add-RigComponent $rig (Join-Path $bin "$($definition.platform)\foo_unison_testdriver.dll")
        if ($definition.component) { Add-RigComponent $rig (Join-Path $bin "$($definition.platform)\foo_unison.dll") }
        Assert-Rig ((Start-Rig $rig) -ge 0) "$($definition.name) started"
        Assert-Rig (Close-RigFirstRunDialog $rig) "$($definition.name): closed the first-run appearance dialog"
        $rigs += [pscustomobject]@{ Rig = $rig; Definition = $definition; Started = Get-Date; Baseline = $null; Cpu = 0.0; Writes = @() }
    }
    Start-Sleep -Seconds 20
    foreach ($item in $rigs) {
        $item.Baseline = Get-ProfileState $item.Rig
        $item.Rig.Process.Refresh()
        $item.Cpu = $item.Rig.Process.TotalProcessorTime.TotalSeconds
    }
    Note "watching $($rigs.Count) idle instances for $Minutes minutes"

    $watch = [Diagnostics.Stopwatch]::StartNew()
    $nextReport = 10
    while ($watch.Elapsed.TotalMinutes -lt $Minutes) {
        Start-Sleep -Seconds 15
        foreach ($item in $rigs) {
            if ($item.Rig.Process.HasExited) { continue }
            $now = Get-ProfileState $item.Rig
            $changed = Compare-ProfileState $item.Baseline $now
            if ($changed.Count -gt 0) {
                $minute = [math]::Round(((Get-Date) - $item.Started).TotalMinutes, 2)
                $item.Writes += [pscustomobject]@{ Minute = $minute; Files = $changed }
                Note "$($item.Definition.name): profile written $minute min after its start: $($changed -join ', ')"
                $item.Baseline = $now
            }
        }
        if ($watch.Elapsed.TotalMinutes -ge $nextReport) {
            Write-Rig "  $nextReport minutes"
            $nextReport += 10
        }
    }

    foreach ($item in $rigs) {
        $name = $item.Definition.name
        Assert-Rig (-not $item.Rig.Process.HasExited) "$name is still running"
        if ($item.Rig.Process.HasExited) { continue }
        $item.Rig.Process.Refresh()
        $cpu = [math]::Round($item.Rig.Process.TotalProcessorTime.TotalSeconds - $item.Cpu, 2)
        $item.Cpu = $cpu
        Note "$name used $cpu s of processor time in $Minutes minutes, working set $([math]::Round($item.Rig.Process.WorkingSet64 / 1MB, 1)) MB, private $([math]::Round($item.Rig.Process.PrivateMemorySize64 / 1MB, 1)) MB, threads $($item.Rig.Process.Threads.Count), handles $($item.Rig.Process.HandleCount)"
    }

    $with = $rigs | Where-Object { $_.Definition.name -eq 'idle-1.6.20-with' }
    $without = $rigs | Where-Object { $_.Definition.name -eq 'idle-1.6.20-without' }
    $early = @($with.Writes | Where-Object { $_.Minute -lt 59.5 })
    $fallback = @($with.Writes | Where-Object { $_.Minute -ge 59.5 -and $_.Minute -le 61 })
    Assert-Rig ($early.Count -eq 0) "1.6.20 with the component wrote nothing to its profile in the first 59.5 idle minutes ($($early.Count) writes)"
    if ($Minutes -ge 61) { Assert-Rig ($fallback.Count -eq 1) "the fallback save came once, around minute 60 ($(@($with.Writes | ForEach-Object { $_.Minute }) -join ', '))" }
    Assert-Rig ($without.Writes.Count -eq 0) "1.6.20 without the component wrote nothing at all ($($without.Writes.Count) writes)"
    Assert-Rig (($with.Cpu - $without.Cpu) -lt 1.0) "the component adds under 1 s of processor time per idle hour on 1.6.20 ($($with.Cpu) s against $($without.Cpu) s)"
    $with2 = $rigs | Where-Object { $_.Definition.name -eq 'idle-2.26.3-x64-with' }
    $without2 = $rigs | Where-Object { $_.Definition.name -eq 'idle-2.26.3-x64-without' }
    Assert-Rig (($with2.Cpu - $without2.Cpu) -lt 1.0) "and on 2.26.3 x64 ($($with2.Cpu) s against $($without2.Cpu) s)"
    Note "2.26.3 profile writes while idle: with the component $($with2.Writes.Count), without $($without2.Writes.Count)"

    foreach ($item in $rigs) {
        $stopped = Stop-Rig $item.Rig
        Assert-Rig $stopped.Clean "$($item.Definition.name) closed with exit code $($stopped.ExitCode)"
        $crashes = Get-RigCrashReports $item.Rig
        Assert-Rig ($crashes.Count -eq 0) "$($item.Definition.name): no crash report ($($crashes.Count))"
    }
} catch {
    Assert-Rig $false "scenario stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
} finally {
    Complete-RigRun $Out
}

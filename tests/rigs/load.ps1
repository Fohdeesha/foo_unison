#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

try {
    $cache = Join-Path $root 'cache'
    $rigRoot = Join-Path $root 'rigs'
    $bin = Join-Path $root 'build\bin'
    $package = Join-Path $root 'build\package\foo_unison.fb2k-component'
    $unpacked = Join-Path $Out 'package'

    $header = Get-Content (Join-Path $root 'src\host\version.h') -Raw
    $parts = foreach ($name in 'MAJOR', 'MINOR', 'PATCH') {
        if ($header -notmatch "#define UNISON_VERSION_$name (\d+)") { throw "UNISON_VERSION_$name not found" }
        $Matches[1]
    }
    $expected = "foo_unison`tUnison`t$($parts -join '.')"
    Write-Rig "expected component line: $($expected -replace "`t", ' | ')"

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::ExtractToDirectory($package, $unpacked)
    $packaged = @{
        Win32 = Join-Path $unpacked 'foo_unison.dll'
        x64 = Join-Path $unpacked 'x64\foo_unison.dll'
    }
    Assert-Rig (Test-Path $packaged.Win32) 'the package holds foo_unison.dll at its root'
    Assert-Rig (Test-Path $packaged.x64) 'the package holds x64\foo_unison.dll'

    $rigs = @(
        @{ name = 'fb2k-1.6.20-x86'; installer = 'foobar2000_v1.6.20.exe'; platform = 'Win32'; oldRuntime = $false },
        @{ name = 'fb2k-2.26.3-x86'; installer = 'foobar2000_v2.26.3.exe'; platform = 'Win32'; oldRuntime = $false },
        @{ name = 'fb2k-2.26.3-x64'; installer = 'foobar2000-x64_v2.26.3.exe'; platform = 'x64'; oldRuntime = $false },
        @{ name = 'fb2k-1.6.20-x86-oldrt'; installer = 'foobar2000_v1.6.20.exe'; platform = 'Win32'; oldRuntime = $true }
    )

    foreach ($definition in $rigs) {
        Write-Rig "---- $($definition.name)"
        $rig = New-Rig -Root $rigRoot -Name $definition.name -Installer (Join-Path $cache $definition.installer) -Platform $definition.platform
        if ($definition.oldRuntime) {
            $runtime = Set-RigOldRuntime $rig (Join-Path $cache 'oldrt')
            Assert-Rig ($runtime -like '14.26.*') "the install folder carries the 2020 runtime ($runtime)"
        }
        Add-RigComponent $rig (Join-Path $bin "$($definition.platform)\foo_unison_testdriver.dll")

        $baseline = @()
        foreach ($run in 1, 2, 3) {
            $started = Start-Rig $rig
            Assert-Rig ($started -ge 0) "without the component, run ${run}: started ($started ms)"
            if ($started -lt 0) { Save-RigScreenshot (Join-Path $Out "$($definition.name)-baseline-$run-stuck.png"); Stop-RigHard $rig; continue }
            if ($run -eq 1) {
                $components = Invoke-Driver $rig 'components'
                Assert-Rig (@($components | Where-Object { $_ -like 'foo_unison`t*' }).Count -eq 0) 'without the component, foobar2000 lists no foo_unison'
            }
            $stopped = Stop-Rig $rig
            Assert-Rig $stopped.Clean "without the component, run ${run}: closed with exit code $($stopped.ExitCode) ($($stopped.Milliseconds) ms)"
            if ($run -gt 1) { $baseline += [pscustomobject]@{ Start = $started; Stop = $stopped.Milliseconds } }
        }

        Add-RigComponent $rig $packaged[$definition.platform]
        $loaded = @()
        foreach ($run in 1, 2, 3) {
            $started = Start-Rig $rig
            Assert-Rig ($started -ge 0) "with the component, run ${run}: started ($started ms)"
            if ($started -lt 0) {
                Save-RigScreenshot (Join-Path $Out "$($definition.name)-run-$run-stuck.png")
                Stop-RigHard $rig
                foreach ($crash in (Get-RigCrashReports $rig)) { Copy-Item $crash.FullName (Join-Path $Out "$($definition.name)-$($crash.Name)") }
                continue
            }
            $components = Invoke-Driver $rig 'components'
            Assert-Rig ($components -contains $expected) "run ${run}: foobar2000 lists the component with its name and version"
            if ($run -eq 1) {
                $info = Invoke-Driver $rig 'info'
                $info | ForEach-Object { Write-Rig "    $($_ -replace "`t", ' = ')" }
                [IO.File]::WriteAllLines((Join-Path $Out "$($definition.name)-components.txt"), $components)
                [IO.File]::WriteAllLines((Join-Path $Out "$($definition.name)-info.txt"), $info)
                if ($definition.oldRuntime) {
                    Assert-Rig (@($info | Where-Object { $_ -like "msvcp140`t*$($rig.Dir)*14.26.*" }).Count -eq 1) 'the 2020 runtime from the install folder is the one loaded'
                }
                Start-Sleep -Seconds 2
                Save-RigScreenshot (Join-Path $Out "$($definition.name).png")
                Write-Rig "    windows: $((Get-RigWindows $rig) -join ' | ')"
            }
            $stopped = Stop-Rig $rig
            Assert-Rig $stopped.Clean "with the component, run ${run}: closed with exit code $($stopped.ExitCode) ($($stopped.Milliseconds) ms)"
            if ($run -gt 1) { $loaded += [pscustomobject]@{ Start = $started; Stop = $stopped.Milliseconds } }
        }

        $crashes = Get-RigCrashReports $rig
        Assert-Rig ($crashes.Count -eq 0) "no crash report in the profile ($($crashes.Count))"
        foreach ($crash in $crashes) { Copy-Item $crash.FullName (Join-Path $Out "$($definition.name)-$($crash.Name)") }

        if ($baseline.Count -gt 0 -and $loaded.Count -gt 0) {
            $baseStart = ($baseline | Measure-Object Start -Minimum).Minimum
            $baseStop = ($baseline | Measure-Object Stop -Minimum).Minimum
            $withStart = ($loaded | Measure-Object Start -Minimum).Minimum
            $withStop = ($loaded | Measure-Object Stop -Minimum).Minimum
            Write-Rig "  start: $baseStart ms without, $withStart ms with; exit: $baseStop ms without, $withStop ms with"
            Assert-Rig (($withStart - $baseStart) -lt 500) 'start is not slower by 500 ms or more with the component'
            Assert-Rig (($withStop - $baseStop) -lt 500) 'exit is not slower by 500 ms or more with the component'
        }
    }
} catch {
    Assert-Rig $false "scenario stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
} finally {
    Complete-RigRun $Out
}

#requires -Version 5.1
param(
    [string]$Platform = 'x64',
    [string]$Only = '',
    [string]$Case = '',
    [int]$CaseTimeoutSeconds = 900
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$root = Split-Path -Parent $PSScriptRoot
$build = Join-Path $root 'tools\build.ps1'
$task = Join-Path $root 'tools\desktop-task.ps1'
$bothPlatforms = 'Win32+x64'
$suites = @{
    host = @{ only = 'foo_unison' }
    net = @{ only = 'unison_net+net_tests'; program = 'net_tests' }
    core = @{ only = 'unison_core+core_tests'; program = 'core_tests' }
}

function Get-TestSummary($lines) {
    $last = @($lines | Where-Object { "$_" -match '^[\s\uFEFF]*\d+ tests, \d+ failed\s*$' } | Select-Object -Last 1)
    if ($last.Count -eq 0) { return $null }
    if ("$($last[0])" -match '^[\s\uFEFF]*(\d+) tests, (\d+) failed\s*$') { return @{ ran = [int]$Matches[1]; failed = [int]$Matches[2] } }
    return $null
}

$cases = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'mutations.json')) | ConvertFrom-Json

function Test-Named($mutation, $name) {
    return $mutation.filter -like "*$name*" -or ($mutation.suite -eq 'host' -and $mutation.rig -eq $name)
}

function Get-Key($mutation) {
    if ($mutation.suite -eq 'host') { return "host|$($mutation.rig)" }
    return "$($mutation.suite)|$($mutation.filter)"
}

function Invoke-Build($platforms, $only) {
    return @(& powershell -NoProfile -ExecutionPolicy Bypass -File $build -Platforms $platforms -Only $only -SkipTests)
}

function Invoke-Rig($rig, $name) {
    $out = Join-Path $root "results\mutations\$name"
    $output = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $task -Name (Split-Path -Leaf $root) -Script "$root\tests\rigs\$rig.ps1" -Out $out -TimeoutSeconds $CaseTimeoutSeconds)
    $code = $LASTEXITCODE
    $fails = @(Get-Content (Join-Path $out 'rig.log') -Encoding UTF8 -ErrorAction SilentlyContinue | Where-Object { $_ -match '\sFAIL: ' })
    return @{ code = $code; fails = $fails; shown = $(if ($fails.Count -gt 0) { @($fails | Select-Object -First 5) } else { @($output | Select-Object -Last 5) }) }
}

function Get-HostOutcome($mutation, $number) {
    $built = Invoke-Build $bothPlatforms $suites.host.only
    if ($LASTEXITCODE -ne 0) {
        $built | Select-Object -Last 15 | ForEach-Object { Write-Host "    $_" }
        return 'DID NOT BUILD'
    }
    $run = Invoke-Rig $mutation.rig "$number-$($mutation.rig)"
    if ($run.code -eq 0) { return 'MISSED       ' }
    $hits = @($run.fails | Where-Object { $_.Contains($mutation.filter) })
    if ($run.code -eq 1 -and $hits.Count -gt 0) {
        $hits | Select-Object -First 3 | ForEach-Object { Write-Host "    $_" }
        return 'CAUGHT       '
    }
    Write-Host "    the rig $($mutation.rig) ended with $($run.code), and not with a FAIL line that holds [$($mutation.filter)]"
    $run.shown | ForEach-Object { Write-Host "    $_" }
    return 'NOT BY ITS TEST'
}

function Get-UnitOutcome($mutation) {
    $suite = $suites[$mutation.suite]
    $log = Join-Path $root "build\logs\$($suite.program)-$Platform.txt"
    if (Test-Path $log) { Remove-Item $log -Force }
    $runLog = Join-Path $root 'build\logs\mutation-run.txt'
    New-Item -ItemType Directory -Force (Split-Path -Parent $runLog) | Out-Null
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$build`"", '-Platforms', $Platform, '-Only', $suite.only, '-TestFilter', $mutation.filter)
    $process = Start-Process powershell -ArgumentList $arguments -RedirectStandardOutput $runLog -NoNewWindow -PassThru
    $null = $process.Handle
    $finished = $process.WaitForExit($CaseTimeoutSeconds * 1000)
    if (-not $finished) {
        & taskkill.exe /T /F /PID $process.Id 2>&1 | Out-Null
        [void]$process.WaitForExit(30000)
    }
    $code = $process.ExitCode
    $output = @(Get-Content $runLog -ErrorAction SilentlyContinue)
    if (-not $finished) {
        $output | Select-Object -Last 5 | ForEach-Object { Write-Host "    $_" }
        return 'TIMED OUT    '
    } elseif (-not (Test-Path $log)) {
        $output | Select-Object -Last 15 | ForEach-Object { Write-Host "    $_" }
        return 'DID NOT BUILD'
    } elseif ($code -ne 0) {
        $logged = @(Get-Content $log)
        $summary = Get-TestSummary $logged
        $failedTests = @($logged | ForEach-Object { if ("$_" -match '^\s*FAIL\s+(\S+)') { $Matches[1] } })
        if ($summary -and $summary.ran -eq 0) {
            return 'MISSING      '
        } elseif (@($failedTests | Where-Object { $_ -like "*$($mutation.filter)*" }).Count -gt 0) {
            $logged | Where-Object { $_ -match 'FAILED|FAIL ' } | Select-Object -First 3 | ForEach-Object { Write-Host "    $_" }
            return 'CAUGHT       '
        } else {
            Write-Host "    the run failed (exit $code) but no test named like [$($mutation.filter)] failed: $($failedTests -join ', ')"
            $logged | Select-Object -Last 5 | ForEach-Object { Write-Host "    $_" }
            return 'NOT BY ITS TEST'
        }
    } else {
        return 'MISSED       '
    }
}

$candidates = @($cases | Where-Object { if ($Only) { $_.suite -eq $Only } else { $Case -or $_.suite -ne 'host' } })
$names = @($Case -split '\+' | Where-Object { $_ })
$unknown = @($names | Where-Object { $name = $_; @($candidates | Where-Object { Test-Named $_ $name }).Count -eq 0 })
$wanted = @($candidates | Where-Object { $mutation = $_; -not $Case -or @($names | Where-Object { Test-Named $mutation $_ }).Count -gt 0 })
$selected = @(foreach ($suite in 'host', 'net', 'core') { $wanted | Where-Object { $_.suite -eq $suite } })
if ($selected.Count -ne $wanted.Count) { throw "a case names a suite that is not one of $($suites.Keys -join ', ')" }
if ($unknown.Count -gt 0 -or $selected.Count -eq 0) {
    Write-Host "NOT RUN: no case matches -Only '$Only' -Case '$(if ($unknown.Count -gt 0) { $unknown -join '+' } else { $Case })'"
    exit 3
}

$rigs = @($selected | Where-Object { $_.suite -eq 'host' } | ForEach-Object { $_.rig } | Sort-Object -Unique)
if ($rigs.Count -gt 0 -and -not $env:UNISON_DESKTOP) {
    Write-Host "NOT RUN: these cases start foobar2000 on the desktop (rigs $($rigs -join ', ')): use tools\vm.ps1 -Desktop, or leave them out with -Only core or -Only net"
    exit 3
}

$units = @($selected | Where-Object { $_.suite -ne 'host' })
$baselineProblems = @{}
$results = @()
Write-Host '==== baseline: every rig and every case''s filter on the unchanged sources'
$builds = @()
if ($units.Count -gt 0) { $builds += , @($Platform, (@(@('unison_core') + @($units | ForEach-Object { $suites[$_.suite].only }) | Sort-Object -Unique) -join '+')) }
if ($rigs.Count -gt 0) { $builds += , @($bothPlatforms, 'unison_core+unison_net+foo_unison+foo_unison_testdriver') }
foreach ($one in $builds) {
    $built = Invoke-Build $one[0] $one[1]
    if ($LASTEXITCODE -ne 0) {
        Write-Host 'BASELINE FAILED: the unchanged sources did not build'
        $built | Select-Object -Last 15 | ForEach-Object { Write-Host "    $_" }
        exit 3
    }
}
foreach ($rig in $rigs) {
    $run = Invoke-Rig $rig "baseline-$rig"
    if ($run.code -eq 0) {
        Write-Host "baseline ok    [rig $rig]"
    } else {
        $baselineProblems["host|$rig"] = "the rig $rig ends with $($run.code) on the unchanged sources"
        Write-Host "BASELINE FAIL  $($baselineProblems["host|$rig"])"
        $run.shown | ForEach-Object { Write-Host "    $_" }
    }
}
$filters = [ordered]@{}
foreach ($mutation in $units) { $filters[(Get-Key $mutation)] = $mutation }
foreach ($key in @($filters.Keys)) {
    $mutation = $filters[$key]
    $exe = Join-Path $root "build\bin\$Platform\$($suites[$mutation.suite].program).exe"
    $output = @(& $exe $mutation.filter)
    $code = $LASTEXITCODE
    $summary = Get-TestSummary $output
    $problem = ''
    if (-not $summary) {
        $problem = "ended without its summary line (exit $code)"
    } elseif ($summary.ran -eq 0) {
        $problem = 'matches no test'
    } elseif ($code -ne 0 -or $summary.failed -ne 0) {
        $problem = "fails on the unchanged sources ($($summary.failed) of $($summary.ran) failed, exit $code)"
    }
    if ($problem) {
        $baselineProblems[$key] = $problem
        Write-Host "BASELINE FAIL  [$($mutation.filter)] $problem"
        $output | Where-Object { $_ -match 'FAILED|FAIL ' } | Select-Object -First 3 | ForEach-Object { Write-Host "    $_" }
    } else {
        Write-Host "baseline ok    [$($mutation.filter)] $($summary.ran) test(s)"
    }
}

foreach ($mutation in $selected) {
    $key = Get-Key $mutation
    if ($baselineProblems.ContainsKey($key)) {
        $line = "BASELINE FAIL  $($mutation.name)  [$($mutation.filter)] $($baselineProblems[$key])"
        Write-Host $line
        $results += $line
        continue
    }
    $path = Join-Path $root $mutation.file
    $original = [IO.File]::ReadAllText($path)
    $first = $original.IndexOf($mutation.find, [StringComparison]::Ordinal)
    if ($first -lt 0 -or $original.IndexOf($mutation.find, $first + 1, [StringComparison]::Ordinal) -ge 0) {
        $line = "NOT RUN        $($mutation.name): the text to change is not there exactly once in $($mutation.file)"
        Write-Host $line
        $results += $line
        continue
    }
    if ($mutation.suite -eq 'host' -and $mutation.file -notmatch '^src[\\/]host[\\/]') {
        $line = "NOT RUN        $($mutation.name): a host case may change src/host only, the other libraries are not built again for it"
        Write-Host $line
        $results += $line
        continue
    }
    $outcome = 'NOT RUN      '
    try {
        [IO.File]::WriteAllText($path, $original.Remove($first, $mutation.find.Length).Insert($first, $mutation.replace))
        $outcome = if ($mutation.suite -eq 'host') { Get-HostOutcome $mutation ($results.Count + 1) } else { Get-UnitOutcome $mutation }
    } finally {
        [IO.File]::WriteAllText($path, $original)
    }
    $line = "$outcome  $($mutation.name)  [$($mutation.filter)]"
    Write-Host $line
    $results += $line
}

Write-Host '==== mutation results'
$results | ForEach-Object { Write-Host $_ }
$summary = Join-Path $root 'results\mutations\mutations.txt'
New-Item -ItemType Directory -Force (Split-Path -Parent $summary) | Out-Null
[IO.File]::WriteAllLines($summary, [string[]]$results)
$missed = @($results | Where-Object { $_ -notmatch '^CAUGHT' }).Count
foreach ($one in $builds) {
    $restore = Invoke-Build $one[0] $(if ($one[0] -eq $Platform) { 'unison_core+unison_net+core_tests+net_tests' } else { $one[1] })
    if ($LASTEXITCODE -ne 0) { Write-Host 'the unchanged sources did not build again'; $restore | Select-Object -Last 10 | Out-Host; exit 2 }
}
if ($baselineProblems.Count -gt 0) { Write-Host "BASELINE FAILED: $($baselineProblems.Count) filter(s) match no test or fail on the unchanged sources"; exit 3 }
if ($missed -gt 0) { exit 1 }
exit 0

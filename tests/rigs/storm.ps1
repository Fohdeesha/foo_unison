#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$port = 48421
$rounds = 12
$each = 600
$music = Join-Path $rigFolder 'storm-music'
$burning = @()

try {
    New-Item -ItemType Directory -Force $music | Out-Null
    New-Wav (Join-Path $music '0000.wav') 0.02
    $bytes = [IO.File]::ReadAllBytes((Join-Path $music '0000.wav'))
    foreach ($n in 1..($rounds * $each)) { [IO.File]::WriteAllBytes((Join-Path $music ('{0:D4}.wav' -f $n)), $bytes) }

    $leader = New-Instance 'storm-leader-2.26.3-x64' '2.26.3-x64'
    [void](Add-Playlist $leader 'Big' @(0..2499 | ForEach-Object { 'file://D:\Music\Storm\Big\{0:D5}.flac' -f $_ }))
    [void](Add-Playlist $leader 'Small' (Tracks 'Small' (1..3)))
    $followers = @(foreach ($n in 1..3) { New-Instance "storm-follower-$n-1.6.20" '1.6.20' })
    foreach ($follower in $followers) { [void](Add-Playlist $follower 'Mine' @(Mine 'm1')) }
    Start-Following $leader $followers $port

    $burn = "`$rig = Get-Process -Id $PID; while (-not `$rig.HasExited) { foreach (`$n in 1..200000) { } }"
    $burning = @(foreach ($n in 1..8) { Start-Process powershell.exe -ArgumentList '-NoProfile', '-Command', $burn -WindowStyle Hidden -PassThru })
    $midway = 0
    $unclean = New-Object System.Collections.Generic.List[string]
    foreach ($round in 1..$rounds) {
        $name = "Round $round"
        [void](Add-Playlist $leader $name @(1..$each | ForEach-Object { 'file://' + (Join-Path $music ('{0:D4}.wav' -f ((($round - 1) * $each) + $_))) }))
        foreach ($follower in $followers) {
            if (-not (Wait-RigUntil { (Get-Count $follower $name) -eq $each } 90)) { throw "$($follower.Name): '$name' did not arrive" }
        }
        $read = @(foreach ($follower in $followers) { [int](Get-Field (Invoke-Driver $follower 'infoloaded' @("$(Find-Index $follower $name)")) 'loaded') })
        $midway += @($read | Where-Object { $_ -lt $each }).Count
        Start-Sleep -Milliseconds (@(0, 40, 120, 300)[$round % 4])
        $watch = [Diagnostics.Stopwatch]::StartNew()
        foreach ($follower in $followers) { [void](Start-Process $follower.Exe -ArgumentList '/exit' -WorkingDirectory $follower.Dir -PassThru) }
        $closed = Wait-RigUntil { @($followers | Where-Object { -not $_.Process.HasExited }).Count -eq 0 } 120
        Note "round ${round}: $($read -join ', ') of $each tags read; all closed: $closed after $($watch.ElapsedMilliseconds) ms, exit codes $(@($followers | ForEach-Object { if ($_.Process.HasExited) { $_.Process.ExitCode } else { 'none' } }) -join ', ')"
        foreach ($follower in $followers) { if (-not $follower.Process.HasExited -or $follower.Process.ExitCode -ne 0) { $unclean.Add("$($follower.Name) in round $round") } }
        foreach ($follower in $followers) {
            Stop-RigHard $follower
            if ((Start-Rig $follower 120) -lt 0) { throw "$($follower.Name) did not start again" }
        }
    }
    Assert-Rig ($midway -ge $rounds) "most closings came while tags were still to be read ($midway of $($rounds * 3))"
    Assert-Rig ($unclean.Count -eq 0) "$($rounds * 3) closings of three foobar2000s at a time under load, all with exit code 0 ($($unclean -join ', '))"
    foreach ($process in $burning) { Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue }
    foreach ($follower in $followers) {
        Assert-Mirrors $leader $follower 'after all of them every playlist is there' 60
        Assert-NoCopies $follower 'nothing was copied'
    }
    Close-Rigs (@($leader) + $followers)
} catch {
    Assert-Rig $false "storm stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'storm-stopped.png')
} finally {
    foreach ($process in $burning) { Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue }
    Remove-Item $music -Recurse -Force -ErrorAction SilentlyContinue
    Complete-RigRun $Out
}

$names = @($global:ports.Keys | Where-Object { $global:ports[$_].Process -and -not $global:ports[$_].Process.HasExited } | Sort-Object)
$start = @{}
foreach ($n in $names) { $start[$n] = Get-CpuMs $global:ports[$n] }
$watch = [Diagnostics.Stopwatch]::StartNew()
Start-Sleep -Seconds 600
foreach ($n in $names) {
    $r = $global:ports[$n]
    $r.Process.Refresh()
    "{0}: {1} ms of processor time in {2:N0} s idle, working set {3:N1} MB, handles {4}" -f $n, ((Get-CpuMs $r) - $start[$n]), $watch.Elapsed.TotalSeconds, ($r.Process.WorkingSet64 / 1MB), $r.Process.HandleCount
}

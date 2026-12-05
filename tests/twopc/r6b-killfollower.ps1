$F2 = Use-Port 'R-f2'
$before = Get-BackupFolders $F2
$watch = [Diagnostics.Stopwatch]::StartNew()
$seen = $null
while ($watch.Elapsed.TotalSeconds -lt 180) {
    $rows = Get-Brief $F2
    $seen = @($rows | ForEach-Object { $_ } | Where-Object { $_.Name -ceq 'Big3' }) | Select-Object -First 1
    if ($seen) { break }
    Start-Sleep -Milliseconds 20
}
if (-not $seen) { 'Big3 never appeared on R-f2'; return }
Stop-RigHard $F2
"R-f2 killed when Big3 first showed, with $($seen.Count) entries ({0:N1} s into the step)" -f $watch.Elapsed.TotalSeconds
"start again: $(Start-Port $F2)"
[void](Open-UnisonPage $F2)
Wait-Synced $F2 300 15
Close-UnisonPage $F2
$rows = Get-Brief $F2
"Big3 rows after the restart: $((@($rows | ForEach-Object { $_ } | Where-Object { $_.Name -like 'Big3*' }) | ForEach-Object { "$($_.Name) $($_.Count)" }) -join ' | ')"
"locals: $(Get-LocalCopies $F2)"
"backups before: $($before -join ' | ')"
"backups after: $((Get-BackupFolders $F2) -join ' | ')"
"crash reports: $((Get-RigCrashReports $F2).Count)"

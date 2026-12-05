$watch = [Diagnostics.Stopwatch]::StartNew()
$notes = @()
while ($watch.Elapsed.TotalSeconds -lt 30) {
    foreach ($name in 'R-f2', 'R-f1') {
        $f = Use-Port $name
        $rows = @((Get-Brief $f) | ForEach-Object { $_ } | Where-Object { $_.Name -like 'Big 20000*' })
        $text = "$name " + (($rows | ForEach-Object { "$($_.Name) $($_.Count)" }) -join ', ')
        if ($notes -notcontains $text) { $notes += $text }
    }
    Start-Sleep -Milliseconds 500
}
'Big 20000 on the followers while the leader was killed and restarted:'
$notes

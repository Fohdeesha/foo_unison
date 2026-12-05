$F2 = Use-Port 'R-f2'
$F1 = Use-Port 'R-f1'
foreach ($f in $F2, $F1) {
    [void](Open-UnisonPage $f)
    "$($f.Name) without the key: $(Wait-Status $f '*refused the network key*' 90)"
}
Close-UnisonPage $F1
Set-PageText $F2 $idKey 'unison-key-1' | Out-Null
"R-f2 Apply with the key: $(Push-RigApply $F2)"
"R-f2: $(Wait-Status $F2 'Connected to*' 60)"
Close-UnisonPage $F2
$watch = [Diagnostics.Stopwatch]::StartNew()
$texts = @()
while ($watch.Elapsed.TotalSeconds -lt 330) {
    [void](Open-UnisonPage $F1)
    $s = Get-StatusOf $F1
    Close-UnisonPage $F1 | Out-Null
    if ($texts.Count -eq 0 -or $texts[-1] -notlike "*$s") { $texts += ('{0,6:N0} s  {1}' -f $watch.Elapsed.TotalSeconds, $s) }
    Start-Sleep -Seconds 15
}
'R-f1 status over 5.5 minutes without the key:'
$texts
"R-f1 console: $((@(Get-ConsoleOf $F1 '*Unison*') | Where-Object { $_ -like '*key*' -or $_ -like '*closed*' } | Select-Object -Last 6) -join ' || ')"

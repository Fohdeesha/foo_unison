$L = Use-Port 'S-leader'
$index = [int](Invoke-Driver $L 'create' @('Big3'))[0]
"Big3: $((Add-Fake $L $index 300000 'big3') -join ' ')"
Start-Sleep -Seconds 8
Show-Sig $L

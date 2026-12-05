$F2 = Use-Port 'R-f2'
$F1 = Use-Port 'R-f1'
[void](Open-UnisonPage $F2)
"R-f2 with a key, leader without: $(Wait-Status $F2 '*does not have this network key*' 90)"
"R-f2 console: $((@(Get-ConsoleOf $F2 '*Unison*') | Where-Object { $_ -like '*key*' } | Select-Object -Last 3) -join ' || ')"
Set-PageText $F2 $idKey '' | Out-Null
"R-f2 Apply without the key: $(Push-RigApply $F2)"
"R-f2: $(Wait-Status $F2 'Connected to*' 90)"
Close-UnisonPage $F2
[void](Open-UnisonPage $F1)
"R-f1: $(Wait-Status $F1 'Connected to*' 120)"
Close-UnisonPage $F1

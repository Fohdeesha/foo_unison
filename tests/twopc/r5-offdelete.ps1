$F1 = Use-Port 'R-f1'
Set-Role $F1 0
Close-UnisonPage $F1
$mirrors = @((Get-ListsOf $F1) | ForEach-Object { $_ } | Where-Object { $_.Mirror -and $_.Name -notlike 'Storm*' -and $_.Name -ne 'Big 20000' })
$gone = @($mirrors[3].Name, $mirrors[10].Name)
foreach ($name in $gone) {
    $index = Find-IndexOf $F1 $name
    [void](Invoke-Driver $F1 'remove' @("$index"))
}
"removed while Off: $($gone -join ' | ')"
"restart: $(Stop-Port $F1)"
"start: $(Start-Port $F1)"
[void](Invoke-Driver $F1 'console' @('clear'))
Set-Role $F1 2
"R-f1: $(Wait-Status $F1 'Connected to*' 120)"
Start-Sleep -Seconds 20
"status: $(Get-StatusOf $F1)"
Close-UnisonPage $F1
foreach ($name in $gone) { "after following again, '$name' present: $((Find-IndexOf $F1 $name) -ge 0)" }
"console: $((@(Get-ConsoleOf $F1 '*Unison*') | Where-Object { $_ -notlike '*a step took*' -and $_ -notlike '*playlist list*' } | Select-Object -Last 8) -join ' || ')"
"restart: $(Stop-Port $F1)"
"start: $(Start-Port $F1)"
Start-Sleep -Seconds 25
foreach ($name in $gone) { "after a restart, '$name' present: $((Find-IndexOf $F1 $name) -ge 0)" }
"backups: $((Get-BackupFolders $F1) -join ' | ')"

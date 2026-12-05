$S = New-Port 'S-f' 'foobar2000_v1.6.20.exe' 'Win32'
Start-Port $S
"verbose: $((Invoke-Driver $S 'advconfig' @($verboseGuid, '1')) -join ' ')"
[void](Invoke-Driver $S 'stall' @('start'))
[void](Open-UnisonPage $S)
[void](Set-PageChoice $S $idRole 2)
Start-Sleep -Seconds 4
$count = Get-PageChoiceCount $S $idMain
"search with two leaders on the network: $count choices, selected $(Get-PageChoice $S $idMain); status: $(Get-StatusOf $S)"
[void](Set-PageTyped $S $idAddress 'robot-pc')
"Apply: $(Push-RigApply $S)"
'S-f (typed robot-pc):'
Wait-Synced $S 300 15
Close-UnisonPage $S
"stall: $((Invoke-Driver $S 'stall' @('read'))[0] -replace "`t", ' ')"
Show-Sig $S -Mirrors
"backups: $((Get-BackupFolders $S) -join ' | ')"
"console: $((@(Get-ConsoleOf $S '*Unison*') | Where-Object { $_ -notlike '*a step took*' -and $_ -notlike '*playlist list*' } | Select-Object -Last 6) -join ' || ')"

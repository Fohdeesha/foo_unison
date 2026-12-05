$U = Use-Port 'R-up'
$before = (Get-BackupFolders $U).Count
[void](Open-UnisonPage $U)
[void](Set-PageTyped $U $idAddress 'robot-pc')
"typed robot-pc (another leader), Apply: $(Push-RigApply $U)"
"  $(Wait-Status $U 'Connected to*ROBOT-PC*' 90)"
Start-Sleep -Seconds 10
Close-UnisonPage $U | Out-Null
$after = Get-BackupFolders $U
"backups: $before before, $($after.Count) after; newest: $($after[-1])"
"console: $((@(Get-ConsoleOf $U '*Unison*') | Select-Object -Last 5) -join ' || ')"

$U = New-Port 'R-up' 'foobar2000_v1.6.20.exe' 'Win32' (Join-Path $work 'bin\foo_unison-0.6.0.fb2k-component')
Start-Port $U
"components: $(Get-UnisonComponent $U)"
Set-Role $U 2 '192.168.1.55'
'R-up on 0.6.0 (typed 192.168.1.55):'
Wait-Synced $U 300 15
Close-UnisonPage $U
$victim = @((Get-ListsOf $U) | ForEach-Object { $_ } | Where-Object { $_.Mirror -and $_.Name -notlike 'Storm*' -and $_.Name -notlike 'Big*' })[5].Name
[void](Invoke-Driver $U 'remove' @("$(Find-IndexOf $U $victim)"))
Start-Sleep -Seconds 5
"deleted mirror '$victim' on 0.6.0"
Show-Sig $U -Mirrors
$before = Get-BackupFolders $U
"close: $(Stop-Port $U)"
$dll = Get-PackageDll (Join-Path $work 'bin\foo_unison.fb2k-component') 'Win32' (Join-Path $work 'unpacked\R-up-new')
Copy-Item $dll (Join-Path $U.Dir 'components\foo_unison.dll') -Force
"start with the new build: $(Start-Port $U)"
"components: $(Get-UnisonComponent $U)"
[void](Open-UnisonPage $U)
'R-up after the upgrade:'
Wait-Synced $U 300 15
Close-UnisonPage $U
"'$victim' present after the upgrade: $((Find-IndexOf $U $victim) -ge 0)"
"locals: $(Get-LocalCopies $U)"
"backups before: $($before -join ' | ')"
"backups after: $((Get-BackupFolders $U) -join ' | ')"
Show-Sig $U -Mirrors
"console: $((@(Get-ConsoleOf $U '*Unison*') | Select-Object -Last 8) -join ' || ')"

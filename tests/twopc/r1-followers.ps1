$F2 = New-Port 'R-f2' 'foobar2000_v2.26.3.exe' 'Win32'
$F1 = New-Port 'R-f1' 'foobar2000_v1.6.20.exe' 'Win32'
Start-Port $F2
Start-Port $F1
foreach ($f in $F2, $F1) { "verbose $($f.Name): $((Invoke-Driver $f 'advconfig' @($verboseGuid, '1')) -join ' ')" }
foreach ($f in $F2, $F1) {
    $own = [int](Invoke-Driver $f 'create' @('Own list'))[0]
    [void](Add-Fake $f $own 7 'own')
}
Set-Role $F2 2 'studio-pc'
'R-f2 (typed studio-pc):'
Wait-Synced $F2
Close-UnisonPage $F2
Set-Role $F1 2 'studio-pc:47816'
'R-f1 (typed studio-pc:47816):'
Wait-Synced $F1
Close-UnisonPage $F1
foreach ($f in $F2, $F1) {
    Show-Sig $f -Mirrors
    Save-ListsOf $f 'after-follow'
    "$($f.Name) backups: $((Get-BackupFolders $f) -join ' | ')"
    "$($f.Name) console: $((@(Get-ConsoleOf $f '*Unison*') | Where-Object { $_ -notlike '*a step took*' -and $_ -notlike '*playlist list*' } | Select-Object -Last 8) -join ' || ')"
}

$H = New-Port 'S-h4' 'foobar2000-x64_v2.26.3.exe' 'x64'
$O = New-Port 'S-h4old' 'foobar2000-x64_v2.26.3.exe' 'x64' (Join-Path $work 'bin\foo_unison-0.6.0.fb2k-component')
foreach ($r in $H, $O) {
    Start-Port $r
    $own = [int](Invoke-Driver $r 'create' @('Own list'))[0]
    [void](Add-Fake $r $own 5 'own')
    "$($r.Name) components: $(Get-UnisonComponent $r)"
    Set-Role $r 2 'robot-pc'
    Start-Sleep -Seconds 3
    "$($r.Name) status with the leader not running: $(Get-StatusOf $r)"
    "$($r.Name) touched a follow option (Read tags): $(Push-PageButton $r $idTags)"
    "$($r.Name) backups: $((Get-BackupFolders $r) -join ' | ')"
}

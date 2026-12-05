foreach ($name in 'S-h4', 'S-h4old') {
    $r = Use-Port $name
    "$name before Apply: $(Wait-Status $r 'Connected to*' 120)"
    Start-Sleep -Seconds 8
    "$name backups before Apply: $((Get-BackupFolders $r) -join ' | ')"
    [void](Invoke-Driver $r 'console' @('clear'))
    "$name Apply on the page opened before the leader was learned: $(Push-RigApply $r)"
    Start-Sleep -Seconds 12
    "$name status: $(Get-StatusOf $r)"
    "$name backups after Apply: $((Get-BackupFolders $r) -join ' | ')"
    "$name console: $((@(Get-ConsoleOf $r '*Unison*') | Where-Object { $_ -notlike '*a step took*' -and $_ -notlike '*playlist list*' } | Select-Object -Last 8) -join ' || ')"
    Close-UnisonPage $r | Out-Null
    [void](Open-UnisonPage $r)
    "$name page opened again: leader choice $(Get-PageChoice $r $idMain) of $(Get-PageChoiceCount $r $idMain), address '$(Get-PageText $r $idAddress)'"
    Close-UnisonPage $r | Out-Null
}

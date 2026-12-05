$U = Use-Port 'R-up'
foreach ($typed in 'no-such-pc-zz', '192.168.1.55 extra', ' studio-pc ', 'studio-pc:99999') {
    [void](Open-UnisonPage $U)
    [void](Set-PageTyped $U $idAddress $typed)
    "typed '$typed', Apply: $(Push-RigApply $U)"
    Start-Sleep -Seconds 12
    "  status: $(Get-StatusOf $U)"
    "  address box now: '$(Get-PageText $U $idAddress)'"
    Close-UnisonPage $U | Out-Null
}
[void](Open-UnisonPage $U)
[void](Set-PageTyped $U $idAddress '192.168.1.55')
"back to the IP, Apply: $(Push-RigApply $U)"
"  $(Wait-Status $U 'Connected to*' 60)"
Close-UnisonPage $U | Out-Null
"console: $((@(Get-ConsoleOf $U '*Unison*') | Select-Object -Last 10) -join ' || ')"
"backups: $((Get-BackupFolders $U) -join ' | ')"

$U = Use-Port 'R-up'
if ($U.Process -and -not $U.Process.HasExited) { Stop-Port $U }
$dll = Get-PackageDll (Join-Path $work 'bin\foo_unison-new.fb2k-component') 'Win32' (Join-Path $work 'unpacked\R-up-newer')
Copy-Item $dll (Join-Path $U.Dir 'components\foo_unison.dll') -Force
"DLL now: $((Get-FileHash (Join-Path $U.Dir 'components\foo_unison.dll')).Hash.Substring(0, 16))"
"start: $(Start-Port $U)"
[void](Open-UnisonPage $U)
"R-up: $(Wait-Status $U 'Connected to*' 60)"
Close-UnisonPage $U | Out-Null
"backups before the typed addresses: $((Get-BackupFolders $U).Count)"

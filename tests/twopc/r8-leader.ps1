$R = New-Port 'R-leader' 'foobar2000_v1.6.20.exe' 'Win32'
Start-Port $R
"verbose: $((Invoke-Driver $R 'advconfig' @($verboseGuid, '1')) -join ' ')"
$source = Get-ChildItem (Join-Path $env:APPDATA 'foobar2000\unison-backups') -Directory | Where-Object { $_.Name -like '*before following' } | Sort-Object Name | Select-Object -First 1
$library = Join-Path $R.Profile 'unison-backups\library'
New-Item -ItemType Directory -Force $library | Out-Null
Copy-Item (Join-Path $source.FullName '*.fpl') $library
$files = @(Get-ChildItem $library -Filter '*.fpl' | Sort-Object Name)
$loaded = 0
$entries = 0
foreach ($f in $files) {
    try {
        $answer = Invoke-Driver $R 'loadfile' @('library', $f.BaseName, $f.BaseName) 120
        $entries += [int](($answer[0] -split "`t")[1])
        $loaded++
    } catch {
        "load failed for $($f.BaseName): $($_.Exception.Message)"
    }
}
"library from '$($source.Name)': $loaded of $($files.Count) playlists, $entries entries"
Set-Role $R 1
"R-leader: $(Wait-Status $R 'Listening on port*' 90)"
"H3: port typed 99999 on a leader on 47816"
Set-PageTyped $R $idPort '99999' | Out-Null
Start-Sleep -Milliseconds 500
"Apply enabled and pressed: $(Push-RigApply $R)"
Start-Sleep -Seconds 1
"port box after Apply: '$(Get-PageText $R $idPort)'; status: $(Get-StatusOf $R)"
Close-UnisonPage $R
Show-Sig $R

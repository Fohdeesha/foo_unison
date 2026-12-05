$L = New-Port 'S-leader' 'foobar2000-x64_v2.26.3.exe' 'x64'
Start-Port $L
"verbose: $((Invoke-Driver $L 'advconfig' @($verboseGuid, '1')) -join ' ')"
$source = Get-ChildItem (Join-Path $env:APPDATA 'foobar2000\unison-backups') -Directory | Where-Object { $_.Name -like '*before following' } | Sort-Object Name | Select-Object -First 1
$library = Join-Path $L.Profile 'unison-backups\library'
New-Item -ItemType Directory -Force $library | Out-Null
Copy-Item (Join-Path $source.FullName '*.fpl') $library
$files = @(Get-ChildItem $library -Filter '*.fpl' | Sort-Object Name)
"library from '$($source.Name)': $($files.Count) files"
$loaded = 0
$entries = 0
foreach ($f in $files) {
    try {
        $answer = Invoke-Driver $L 'loadfile' @('library', $f.BaseName, $f.BaseName) 120
        $entries += [int](($answer[0] -split "`t")[1])
        $loaded++
    } catch {
        "load failed for $($f.BaseName): $($_.Exception.Message)"
    }
}
"loaded $loaded playlists, $entries entries"
$big = [int](Invoke-Driver $L 'create' @('Big 20000'))[0]
"big: $((Add-Fake $L $big 20000 'big') -join ' ')"
$uni = [int](Invoke-Driver $L 'create' @("Ünïcødé ✓ 日本語 — ﬁ ÆØÅ"))[0]
"unicode: $((Add-Fake $L $uni 50 'ünï ✓ 日本') -join ' ')"
$auto = [int](Invoke-Driver $L 'create' @('Auto test'))[0]
try { [void](Invoke-Driver $L 'autoplaylist' @("$auto", '%path% HAS big')); 'autoplaylist made' } catch { "autoplaylist refused: $($_.Exception.Message)" }
Save-ListsOf $L 'start'
Set-Role $L 1
Wait-Status $L 'Listening on port*' 60
Close-UnisonPage $L
@(Get-ConsoleOf $L '*Unison*') | Select-Object -Last 5
Show-Sig $L

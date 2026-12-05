$want = '__WANT__'
foreach ($name in @(__NAMES__)) {
    $f = Use-Port $name
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $seen = ''
    while ($watch.Elapsed.TotalSeconds -lt 240) {
        $lines = Get-Signature $f -MirrorsOnly
        $seen = Get-SigHash $lines
        if ($seen -eq $want) { break }
        Start-Sleep -Seconds 2
    }
    if ($seen -eq $want) {
        "$name mirrors equal the leader's shared playlists ($want), seen {0:N1} s after this step started" -f $watch.Elapsed.TotalSeconds
    } else {
        "$name NOT EQUAL after 240 s: $(Show-Sig $f -Mirrors)"
    }
    "$name locals: $(Get-LocalCopies $f), backups: $((Get-BackupFolders $f) -join ' | ')"
}

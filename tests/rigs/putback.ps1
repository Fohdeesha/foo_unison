#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$port = 48351
$slashed = 'AC/DC: Live?'
$spaced = ' Spaced '

function Restore-Backup($rig, [string]$row, [string]$what, [switch]$Leads) {
    Assert-Rig (Open-UnisonPage $rig) "$($rig.Name): the page opens"
    Assert-Rig (Push-AskingButton $rig $titlePage $idRestore) "$($rig.Name): Restore backup pressed on the page"
    if (-not (Wait-RigUntil { Test-WindowOpen $rig $titleRestore } 8)) { throw "$($rig.Name): the window for restoring did not open" }
    $rows = Get-WindowRows $rig $titleRestore $idBackupList
    foreach ($line in $rows) { Note "$($rig.Name) backup: $($line.Name) | $($line.Description)" }
    Save-RigWindowShot $rig $titleRestore (Join-Path $Out "$($rig.Name)-restore.png")
    $note = Get-WindowText $rig $titleRestore $idRestoreResult
    $place = -1
    for ($i = 0; $i -lt $rows.Count; $i++) { if ("$($rows[$i].Name) $($rows[$i].Description)" -like $row) { $place = $i; break } }
    if ($place -lt 0) { throw "$($rig.Name): no backup like '$row' is listed" }
    $before = Get-Lists $rig
    Assert-Rig ((Select-ListItem $rig $titleRestore $idBackupList $place) -and (Wait-RigUntil { [RigWindows]::PostClick([uint32]$rig.Process.Id, $titleRestore, 1) } 3)) "$($rig.Name): $what chosen and Restore pressed"
    $done = Wait-RigUntil { (Get-WindowText $rig $titleRestore $idRestoreResult) -like '*added at the end of the list*' } 20
    $result = Get-WindowText $rig $titleRestore $idRestoreResult
    Assert-Rig $done "$($rig.Name): the window says what it did: '$result'"
    [void](Invoke-RigButton $rig $titleRestore 'Close')
    Assert-Rig (Wait-RigUntil { -not (Test-WindowOpen $rig $titleRestore) } 5) "$($rig.Name): the window closes"
    Assert-Rig (Close-UnisonPage $rig) "$($rig.Name): the page closes"
    $after = Get-Lists $rig
    $kept = @($after | Select-Object -First $before.Count)
    $new = @($after | Select-Object -Skip $before.Count)
    $signature = { param($lists) return (@($lists | ForEach-Object { "$($_.Name)`n$($_.Tag)`n$($_.LeaderId)`n$($_.Entries -join "`n")" }) -join "`n--`n") }
    Assert-Rig ((& $signature $kept) -ceq (& $signature $before)) "$($rig.Name): the $($before.Count) playlists that were there are exactly as before, in their places"
    Assert-Rig (@($new | Where-Object { $_.Mirror -or (-not $Leads -and $_.LeaderId -ne '') }).Count -eq 0) "$($rig.Name): the new ones carry no mark"
    return [pscustomobject]@{ Rows = $rows; Note = $note; Result = $result; New = $new }
}

function Assert-Rows($rig, $rows, [string]$what) {
    $folders = [string[]](Get-BackupNames $rig)
    [Array]::Sort($folders, [StringComparer]::Ordinal)
    [Array]::Reverse($folders)
    $expected = @($folders | ForEach-Object { $_.Substring(0, 13) + ':' + $_.Substring(14, 2) + ' ' + $_.Substring(20) }) -join ' | '
    $listed = @($rows | ForEach-Object { $_.Name + ' ' + ($_.Description -replace '^Why: (.*)[;,] Playlists: \d+$', '$1') }) -join ' | '
    Assert-Rig ($folders.Count -ge 2 -and $listed -ceq $expected) "$($rig.Name): $what ($listed)$(if ($listed -cne $expected) { " - expected $expected" })"
}

function Assert-Added($rig, $answer, $expected, [string]$what) {
    $difference = Compare-RigLists $expected $answer.New
    Assert-Rig ($difference -eq '') "$($rig.Name): $what ($(@($answer.New | ForEach-Object { "'$($_.Name)'" }) -join ', '))$(Show-Difference $difference)"
}

function Copy-Backup($from, [string]$folder, $to, [string]$as) {
    $target = Join-Path $to.Profile "unison-backups\$as"
    New-Item -ItemType Directory -Force $target | Out-Null
    Get-ChildItem -LiteralPath (Join-Path $from.Profile "unison-backups\$folder") -File | Copy-Item -Destination $target -Force
    return $target
}

try {
    $leader = New-Instance 'putback-leader-2.26.3-x86' '2.26.3-x86'
    $followers = @((New-Instance 'putback-follower-1.6.20' '1.6.20'), (New-Instance 'putback-follower-2.26.3-x64' '2.26.3-x64'))
    foreach ($name in 'Goes', 'Rock', 'Jazz', 'Blues', 'Pop') { [void](Add-Playlist $leader $name (Tracks $name (1..3))) }
    foreach ($follower in $followers) {
        [void](Add-Playlist $follower $slashed (Tracks 'ACDC' (1..2)))
        [void](Add-Playlist $follower $spaced (Tracks 'Spaced' 1))
        [void](Add-Playlist $follower 'Twin' (Tracks 'Twin' (1..2)))
        [void](Add-Playlist $follower 'Twin' (Tracks 'Twin' (3..5)))
    }
    Start-Following $leader $followers $port
    $goes = Get-List $leader 'Goes'
    [void](Invoke-Driver $leader 'remove' @("$($goes.Index)"))
    foreach ($follower in $followers) { Assert-Rig (Wait-RigUntil { -not (Test-List $follower 'Goes') -and (Find-Backups $follower $reason.Deleting).Count -eq 1 } 20) "$($follower.Name): the mirror the leader deleted is saved and gone" }

    foreach ($follower in $followers) {
        $label = $follower.Name
        Write-Rig "---- $label, as a follower"
        $all = Restore-Backup $follower "*$($reason.Following)*" 'the backup from before following'
        $first = "$($all.Rows[0].Name) $($all.Rows[0].Description)"
        $last = "$($all.Rows[$all.Rows.Count - 1].Name) $($all.Rows[$all.Rows.Count - 1].Description)"
        Assert-Rows $follower $all.Rows 'every backup folder is listed, the newest first, with the time and the reason'
        Assert-Rig ($first -like "*$($reason.Deleting)*" -and $last -like "*$($reason.Following)*") "${label}: the deleted mirror's comes first, the one from before following last ($first / $last)"
        Assert-Rig ($first -match 'Playlists: 1\b' -and $last -match "Playlists: $($follower.Own.Count)\b") "${label}: with the number of playlists in each (1 and $($follower.Own.Count))"
        Assert-Rig ($first -match "^$(Get-Date -Format 'yyyy-MM-dd') \d\d:\d\d ") "${label}: with the time it was saved"
        Assert-Rig ($all.Result -like ($say.Restored -f "$($follower.Own.Count) playlists were")) "${label}: the window counts them: '$($all.Result)'"
        Assert-Added $follower $all $follower.Own 'every playlist came back under its real name with its tracks'
        $one = Restore-Backup $follower "*$($reason.Deleting)*" 'the backup of the deleted mirror'
        Assert-Rig ($one.Result -like ($say.Restored -f '1 playlist was')) "${label}: the window says one: '$($one.Result)'"
        Assert-Added $follower $one @($goes) 'the deleted mirror came back as a playlist of its own'
        Assert-Stays $follower 'Goes' $goes.Paths 'it stays its own' 3 'own'

        Write-Rig "---- $label, while Off: a backup without names.txt, and one with a damaged file"
        Set-RoleOff $follower
        $folder = (Find-Backups $follower $reason.Following)[0].Name
        $plain = Copy-Backup $follower $folder $follower "2020-01-01 00-00-00 $($reason.Following)"
        $names = Join-Path $plain 'names.txt'
        Assert-Rig (Test-Path -LiteralPath $names) "${label}: the names lie beside the files in names.txt"
        Remove-Item -LiteralPath $names -Force -ErrorAction SilentlyContinue
        $broken = Copy-Backup $follower $folder $follower "2020-01-02 00-00-00 $($reason.Following)"
        $victim = @(Get-ChildItem -LiteralPath $broken -Filter 'AC_DC*.fpl')[0]
        [IO.File]::WriteAllBytes($victim.FullName, [byte[]](1..40))
        $nameless = Restore-Backup $follower '2020-01-01*' 'the backup without names.txt'
        Assert-Rows $follower $nameless.Rows 'the two older ones are listed last'
        $found = @($nameless.New | ForEach-Object { $_.Name })
        Assert-Rig ($nameless.New.Count -eq $follower.Own.Count -and $found -ccontains 'AC_DC_ Live_' -and $found -ccontains 'Twin (2)') "${label}: they came back under the names of the files ($($found -join ', '))"
        Add-ExpectedLine $follower 'not everything came back'
        $part = Restore-Backup $follower '2020-01-02*' 'the backup with a damaged file'
        Assert-Rig ($part.Result -like ($say.RestoredPart -f "$($follower.Own.Count - 1) playlists were", 'AC*DC*')) "${label}: the window names the one it could not read: '$($part.Result)'"
        Assert-Added $follower $part @($follower.Own | Where-Object { $_.Name -cne $slashed }) 'the others came back'
    }

    Write-Rig '---- on the leader'
    [void](Copy-Backup $followers[0] (Find-Backups $followers[0] $reason.Deleting)[0].Name $leader "2020-01-03 00-00-00 $($reason.Deleting)")
    $given = Restore-Backup $leader '2020-01-03*' 'the copied backup' -Leads
    Assert-Rig ($given.Note -like $say.RestoreLeader) "$($leader.Name): the window says that followers get them too: '$($given.Note)'"
    Assert-Added $leader $given @($goes) 'the playlist came back on the leader'
    Set-Follower $followers[1] $port
    Assert-List $followers[1] 'Goes' $goes.Paths 'and its follower mirrors it again'
    Close-Rigs (@($leader) + $followers)
} catch {
    Assert-Rig $false "putback stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'putback-stopped.png')
} finally {
    Complete-RigRun $Out
}

#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$loadPlaylist = 'D94393D4-9DBB-4E5C-BE8C-BE9CA80E214D'
$port = 48081
$u = [char]0x00DC
$o = [char]0x00F6
$a = [char]0x00C4
$note = [char]0x266B
$longFolder = "restore $($u)nic$($o)de f$($o)lder with spaces and a name long enough to take a backup path past the old limit"
$longName = "$($a)rger $note " + ('x' * 100)

function Get-NewLists($rig, $before) {
    $after = Get-Lists $rig
    return ,@($after | Where-Object {
        $item = $_
        @($before | Where-Object { $_.Name -ceq $item.Name -and (($_.Entries -join "`n") -ceq ($item.Entries -join "`n")) }).Count -eq 0
    })
}

function Restore-ThroughMenu($rig, [string]$file, [string]$what) {
    $before = Get-Lists $rig
    $id = [uint32]$rig.Process.Id
    [void][RigWindows]::Activate($id, 'foobar2000')
    Start-Sleep -Milliseconds 500
    $reply = Send-Driver $rig 'mainmenu' @($loadPlaylist)
    $dialog = Wait-RigUntil { [RigWindows]::FindAnyWindow('Load Playlist') -ne [IntPtr]::Zero } 30
    Assert-Rig $dialog "${what}: File > Load playlist opened its file dialog"
    if (-not $dialog) {
        Write-RigWindows $rig 'no Load playlist dialog'
        if (Test-Path $reply) { Note "the menu command answered: $((Get-Content -LiteralPath $reply) -join ' ')" }
        Save-RigScreenshot (Join-Path $Out "$($rig.Name.Substring($rig.Name.Length - 6))-no-dialog.png")
        return $null
    }
    $owner = [RigWindows]::WindowProcess([RigWindows]::FindAnyWindow('Load Playlist'))
    $owning = Get-Process -Id $owner -ErrorAction SilentlyContinue
    Note "${what}: the dialog belongs to process $owner ($(if ($owning) { "$($owning.Name), $($owning.Path)" } else { 'gone' }); this foobar2000 is $id)"
    Start-Sleep -Milliseconds 500
    Save-RigScreenshot (Join-Path $Out "$($rig.Name.Substring($rig.Name.Length - 6))-load-dialog.png")
    Assert-Rig ([RigWindows]::SetAnyFileName('Load Playlist', $file) -ge 1) "${what}: the file name typed into the dialog"
    Start-Sleep -Milliseconds 300
    Assert-Rig ([RigWindows]::ClickAnyControl('Load Playlist', 1)) "${what}: Open pressed"
    $closed = Wait-RigUntil { [RigWindows]::FindAnyWindow('Load Playlist') -eq [IntPtr]::Zero } 20
    Assert-Rig $closed "${what}: the dialog closed"
    $arrived = Wait-RigUntil { (Get-NewLists $rig $before).Count -gt 0 } 20
    Assert-Rig $arrived "${what}: a new playlist appeared after Open"
    if (-not $arrived) { Write-RigWindows $rig 'after Open' }
    $answered = Wait-RigUntil { Test-Path $reply } 20
    Assert-Rig $answered "${what}: the menu command finished"
    if ($answered) { Remove-Item $reply -Force -ErrorAction SilentlyContinue }
    return ,(Get-NewLists $rig $before)
}

try {
    $leader = New-Instance 'restore-leader-2.26.3-x64' '2.26.3-x64'
    $one = New-Instance "$longFolder 1.6.20" '1.6.20'
    $two = New-Instance "$longFolder 2.26.3" '2.26.3-x86'
    Note "profile folders: $($one.Profile) ($($one.Profile.Length) characters), $($two.Profile)"

    [void](Add-Playlist $leader 'AC/DC: Live?' (Tracks 'ACDC' (1..2)))
    [void](Add-Playlist $leader 'Rock' (Tracks 'Rock' (1..3)))
    [void](Add-Playlist $leader 'Gone soon' (Tracks 'Gone soon' (1..2)))
    foreach ($i in 1..4) { [void](Add-Playlist $leader "Keep $i" (Tracks "Keep $i" (1..2))) }
    foreach ($follower in $one, $two) {
        [void](Add-Playlist $follower 'AC/DC: Live?' (Tracks 'ACDC' (1..2)))
        [void](Add-Playlist $follower 'CON' (Tracks 'Device' 1))
        [void](Add-Playlist $follower 'Rock' (Tracks 'Rock' (1..3)))
        [void](Add-Playlist $follower 'rock' (Tracks 'small rock' (1..2)))
        [void](Add-Playlist $follower $longName (Tracks 'Long' (1..2)))
    }

    Write-Rig '---- the leader, then two followers in long folders with odd playlist names'
    Set-Leader $leader $port

    foreach ($follower in $one, $two) {
        $before = Get-Lists $follower
        Set-Follower $follower $port
        Start-Sleep -Seconds 3
        $first = Find-Backups $follower $reason.Following
        Assert-Rig ($first.Count -eq 1) "$($follower.Name): one backup of everything ($($first.Count))"
        if ($first.Count -lt 1) { continue }
        $folder = $first[0]
        Note "$($follower.Name) saved: $(@($folder.Files | ForEach-Object { "$($_.Name):$($_.Count)" }) -join ' | ')"
        Assert-Rig ($folder.Files.Count -eq $before.Count) "$($follower.Name): one file for each of its $($before.Count) playlists ($($folder.Files.Count))"
        foreach ($expected in 'AC_DC_ Live_', '_CON', 'Rock', 'rock (2)') {
            Assert-Rig (@($folder.Files | Where-Object { $_.Name -ceq $expected }).Count -eq 1) "$($follower.Name): a file named '$expected.fpl'"
        }
        foreach ($list in $before) {
            $same = @($folder.Files | Where-Object { $_.Problem -eq '-' -and (($_.Entries -join "`n") -ceq ($list.Entries -join "`n")) })
            Assert-Rig ($same.Count -ge 1) "$($follower.Name): '$($list.Name.Substring(0, [Math]::Min(30, $list.Name.Length)))' is in the backup with its $($list.Entries.Count) tracks"
        }
        $long = @($folder.Files | Where-Object { $_.Name.StartsWith("$($a)rger $note") })
        Assert-Rig ($long.Count -eq 1) "$($follower.Name): the long name has one file"
        if ($long.Count -eq 1) {
            $bytes = [Text.Encoding]::UTF8.GetByteCount($long[0].Name)
            $path = Join-Path (Join-Path (Join-Path $follower.Profile 'unison-backups') $folder.Name) "$($long[0].Name).fpl"
            Assert-Rig ($bytes -le 80) "$($follower.Name): the long name was cut to $bytes bytes"
            Assert-Rig ($path.Length -gt 260) "$($follower.Name): that file's path is $($path.Length) characters long, past the old 260"
            Assert-Rig ($long[0].Count -eq 2 -and $long[0].Problem -eq '-') "$($follower.Name): and it reads back with its 2 tracks"
        }
        $taken = Find-Backups $follower $reason.TakingOver
        Assert-Rig ($taken.Count -eq 1) "$($follower.Name): one backup before taking over ($($taken.Count))"
        $now = Get-Lists $follower
        Assert-Rig (@($now | Where-Object { $_.Name -ceq 'rock' -and -not $_.Mirror -and $_.Entries.Count -eq 2 }).Count -eq 1) "$($follower.Name): its own 'rock' is still its own"
        Assert-Rig (@($now | Where-Object { $_.Name -ceq 'CON' -and $_.Entries.Count -eq 1 }).Count -eq 1) "$($follower.Name): its 'CON' is still there"
        Assert-Rig (@($now | Where-Object { $_.Name -ceq 'Gone soon' -and $_.Mirror }).Count -eq 1) "$($follower.Name): the leader's 'Gone soon' arrived"
    }

    Write-Rig '---- the leader deletes one playlist; the followers save it, delete it, and it is loaded back through File > Load playlist'
    $original = @((Get-Lists $one) | Where-Object { $_.Name -ceq 'Gone soon' })
    [void](Invoke-Driver $leader 'remove' @("$(Find-Index $leader 'Gone soon')"))
    Assert-Rig (-not (Test-List $leader 'Gone soon')) 'leader: Gone soon removed'
    foreach ($follower in $one, $two) {
        Assert-Rig (Wait-RigUntil { @((Get-Lists $follower) | Where-Object { $_.Name -ceq 'Gone soon' }).Count -eq 0 } 20) "$($follower.Name): its mirror of Gone soon was deleted"
        $saved = Find-Backups $follower $reason.Deleting
        Assert-Rig ($saved.Count -eq 1) "$($follower.Name): one backup before deleting ($($saved.Count))"
        if ($saved.Count -lt 1) { continue }
        $file = Join-Path (Join-Path (Join-Path $follower.Profile 'unison-backups') $saved[0].Name) 'Gone soon.fpl'
        Assert-Rig (Test-Path -LiteralPath $file) "$($follower.Name): the file is $file"
        $loaded = Restore-ThroughMenu $follower $file $follower.Name
        if ($null -eq $loaded) { continue }
        $match = @($loaded | Where-Object { $original.Count -eq 1 -and (($_.Entries -join "`n") -ceq ($original[0].Entries -join "`n")) })
        Assert-Rig ($match.Count -ge 1) "$($follower.Name): the playlist came back through File > Load playlist with its $($original[0].Entries.Count) tracks (as '$(@($loaded | ForEach-Object { $_.Name }) -join "', '")')"
    }

    Close-Rigs @($leader, $one, $two)
} catch {
    Assert-Rig $false "restore stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'restore-stopped.png')
} finally {
    [void][RigWindows]::CloseAnyWindow('Load Playlist')
    Complete-RigRun $Out
}

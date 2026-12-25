#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [int]$Rounds = 24,
    [int]$Seed = 0
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$port = 48171
if ($Seed -eq 0) { $Seed = Get-Random -Minimum 1 -Maximum 1000000 }
$random = New-Object System.Random $Seed

function Test-Synced($main, $follower) {
    return ((Get-MirrorDifference $main $follower @('Small 3') $follower.Mine) -eq '')
}

function Wait-Synced($main, $follower, [double]$seconds) {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while ($watch.Elapsed.TotalSeconds -lt $seconds) {
        if (Test-Synced $main $follower) { return $true }
        Start-Sleep -Milliseconds 300
    }
    return $false
}

function Numbered([string]$name, [int]$count, [int]$offset) {
    return @(0..($count - 1) | ForEach-Object { "file://D:\Music\Killed\$name\{0:D5} Song {1:D7}.flac" -f ($_ + 1), ($offset + $_) })
}

function Test-MineThere($rig) {
    return @((Get-Lists $rig) | Where-Object { $_.Paths -ccontains $rig.Mine }).Count -gt 0
}

function Edit-Leader($main, [int]$round, [int[]]$bigs, [int[]]$smalls) {
    $done = New-Object System.Collections.Generic.List[string]
    $edits = 1 + $random.Next(3)
    for ($e = 0; $e -lt $edits; $e++) {
        $big = $bigs[$random.Next(4)]
        switch ($random.Next(6)) {
            0 { [void](Invoke-Driver $main 'reverse' @("$big") 60); $done.Add("reverse Big $big") }
            1 {
                [void](Add-Paths $main $big @(0..399 | ForEach-Object { "file://D:\Music\Killed\Round $round\{0:D4}.flac" -f ($e * 1000 + $_) }))
                $done.Add("append 400 to Big $big")
            }
            2 { [void](Invoke-Driver $main 'removeitems' @("$big", "$($random.Next(200))", "$(50 + $random.Next(300))") 60); $done.Add("remove from Big $big") }
            3 { [void](Invoke-Driver $main 'moveitem' @("$big", "$($random.Next(100))", "$(1000 + $random.Next(500))") 60); $done.Add("move in Big $big") }
            4 { $small = $smalls[1 + $random.Next(2)]; [void](Invoke-Driver $main 'rename' @("$small", "Small $round-$e")) ; $done.Add("rename playlist $small") }
            default { $small = $smalls[$random.Next(4)]; Add-Items $main $small @("file://D:\Music\Killed\Small add $round-$e.flac"); $done.Add("add to playlist $small") }
        }
    }
    return ($done -join ', ')
}

try {
    Note "seed $Seed"
    $main = New-Instance 'killed-main' '2.26.3-x64'
    $bigs = @(0..3 | ForEach-Object { [int](Add-Playlist $main "Big $_" (Numbered "Big $_" 2500 ($_ * 10000))) })
    $smalls = @(0..3 | ForEach-Object { [int](Add-Playlist $main "Small $_" (Numbered "Small $_" 30 (90000 + $_ * 100))) })
    Note "leader playlists: big at $($bigs -join ','), small at $($smalls -join ',')"
    Set-Leader $main $port

    $followers = @()
    foreach ($build in '2.26.3-x64', '2.26.3-x86', '1.6.20') {
        $rig = New-Instance "killed-$build" $build
        $rig | Add-Member -NotePropertyName Mine -NotePropertyValue "file://D:\Mine\$($rig.Name).flac"
        Set-Follower $rig $port -Quick
        $followers += $rig
    }
    foreach ($follower in $followers) { Assert-Rig (Wait-Synced $main $follower 120) "$($follower.Name) mirrors the leader" }

    foreach ($follower in $followers) {
        $small = Find-Lists $follower 'Small 0' 'mirror'
        Assert-Rig ($small.Count -eq 1) "$($follower.Name) has one mirror of Small 0"
        Add-Items $follower $small[0].Index @($follower.Mine) '5'
    }
    Start-Sleep -Seconds 4
    foreach ($follower in $followers) {
        $copies = Get-LocalCopies $follower
        Assert-Rig ($copies.Count -eq 0) "$($follower.Name) keeps a track added to a mirror without a copy ($($copies -join ', '))"
        Assert-Rig (Test-MineThere $follower) "$($follower.Name) holds the added track"
        $gone = Find-Lists $follower 'Small 3' 'mirror'
        Assert-Rig ($gone.Count -eq 1) "$($follower.Name) has one mirror of Small 3 to delete"
        [void](Invoke-Driver $follower 'remove' @("$($gone[0].Index)"))
        if ($follower.Name -like '*1.6.20') { [void](Invoke-Driver $follower 'saveconfig' @() 30) }
    }
    Start-Sleep -Seconds 12
    foreach ($follower in $followers) {
        Assert-Rig (-not (Test-List $follower 'Small 3')) "$($follower.Name): the mirror of Small 3 deleted here stays gone before any kill"
        [void](Get-ConsoleLines $follower -Clear)
    }

    $spurious = 0
    for ($round = 1; $round -le $Rounds; $round++) {
        $what = Edit-Leader $main $round $bigs $smalls
        $plan = @($followers | ForEach-Object { [pscustomobject]@{ Rig = $_; Delay = 900 + $random.Next(3600) } } | Sort-Object Delay)
        $waited = 0
        foreach ($item in $plan) {
            Start-Sleep -Milliseconds ($item.Delay - $waited)
            $waited = $item.Delay
            Stop-RigHard $item.Rig
        }
        $delays = ($plan | ForEach-Object { "$($_.Rig.Name) $($_.Delay) ms" }) -join ', '
        foreach ($follower in $followers) { Assert-Rig ((Start-Rig $follower) -ge 0) "round ${round}: $($follower.Name) started again" }
        foreach ($follower in $followers) {
            $synced = Wait-Synced $main $follower 90
            Assert-Rig $synced "round ${round}: $($follower.Name) is in step again after being killed ($what; $delays)"
            $copies = Get-LocalCopies $follower
            if ($copies.Count -gt 0) {
                $spurious++
                Note "round ${round}: $($follower.Name) has copies after the kill: $($copies -join ', ')"
                foreach ($line in (Get-ConsoleLines $follower)) { Note "  $($follower.Name) console: $line" }
            }
            Assert-Rig ($copies.Count -eq 0) "round ${round}: $($follower.Name) made no local copy because of the kill ($what; $delays)"
            Assert-Rig (Test-MineThere $follower) "round ${round}: $($follower.Name) still holds the track added to its mirror"
            $back = Find-Lists $follower 'Small 3'
            Assert-Rig ($back.Count -eq 0) "round ${round}: $($follower.Name): the mirror deleted here before the kills stays gone ($($back.Count) back)"
            $again = Get-ConsoleLines $follower "*$($reason.Following)*" -Clear
            if ($again.Count -gt 0) { Note "round ${round}: $($follower.Name) saved another 'before following' backup after the kill" }
            Assert-Rig ($again.Count -eq 0) "round ${round}: $($follower.Name) remembers it already saved its first backup"
            if ($copies.Count -gt 0) {
                foreach ($list in @((Get-Lists $follower) | Where-Object { -not $_.Mirror -and $_.Name -like '*(local*' } | Sort-Object Index -Descending)) { [void](Invoke-Driver $follower 'remove' @("$($list.Index)")) }
            }
        }
    }
    Note "spurious copies after $Rounds rounds of kills: $spurious"

    Close-Rigs (@($followers) + @($main))
} catch {
    Assert-Rig $false "scenario stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'killed-stopped.png')
} finally {
    Complete-RigRun $Out
}

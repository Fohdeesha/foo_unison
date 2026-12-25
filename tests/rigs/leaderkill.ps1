#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [string]$Only = ''
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

function Add-Set($rig, [string]$name, [int]$count) {
    [void](Add-Playlist $rig $name @(0..($count - 1) | ForEach-Object { "file://D:\Music\Leaderkill\$name\{0:D5}.flac" -f $_ }))
}

function Get-Difference($main, $follower) {
    return (Get-MirrorDifference $main $follower @() $follower.Mine)
}

function Restart-Leader($main, [string]$why) {
    Assert-Rig ((Restart-Killed $main 700) -ge 0) "$($main.Name) started again after the kill ($why)"
}

function Test-All($main, $followers, [string]$what, [double]$timeout = 120) {
    foreach ($follower in $followers) {
        $difference = 'not compared'
        $synced = Wait-RigUntil { $script:last = Get-Difference $main $follower; $script:last -eq '' } $timeout
        if (-not $synced) { $difference = $script:last }
        Assert-Rig $synced "${what}: $($follower.Name) is in step with the leader$(if (-not $synced) { ' - ' + $difference })"
        $lists = Get-Lists $follower
        $extra = Compare-RigLists $follower.Own @($lists | Where-Object { -not $_.Mirror })
        Assert-Rig ($extra -eq '') "${what}: $($follower.Name) has exactly its own playlists besides the mirrors$(Show-Difference $extra)"
        $names = @($lists | Where-Object { $_.Mirror } | ForEach-Object { $_.Name } | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
        Assert-Rig ($names.Count -eq 0) "${what}: $($follower.Name) has no mirror twice ($($names -join ', '))"
        $mine = @($lists | Where-Object { $_.Paths -ccontains $follower.Mine })
        Assert-Rig ($mine.Count -eq 1 -and $mine[0].Mirror) "${what}: $($follower.Name) still holds its own track in its mirror"
        $own = @($lists | Where-Object { $_.Name -eq 'Mine' -and -not $_.Mirror })
        Assert-Rig ($own.Count -eq 1 -and $own[0].Paths.Count -eq 2) "${what}: $($follower.Name) still has its own playlist Mine untouched"
        Assert-Rig (-not $follower.Process.HasExited) "${what}: $($follower.Name) is still running"
        $console = Get-ConsoleLines $follower -Clear
        $changes = @($console | Where-Object { $_ -like $say.LogSynced -or $_ -like $say.LogSavedBackup -or $_ -like $say.LogKeptCopy -or $_ -like $say.LogRefused -or $_ -like $say.LogDecision })
        foreach ($line in $changes) { Note "${what}: $($follower.Name): $line" }
        $deleted = @($console | Where-Object { $_ -like $say.LogSynced -and $_ -match $say.LogDeleted })
        $saved = @($console | Where-Object { $_ -like "*$($reason.Deleting)*" })
        if ($deleted.Count -gt 0 -and $saved.Count -eq 0) { Note "${what}: $($follower.Name) deleted mirrors without a new backup (allowed only when the same content was saved before)" }
        $copies = @($console | Where-Object { $_ -like $say.LogKeptCopy })
        Assert-Rig ($copies.Count -eq 0) "${what}: $($follower.Name) made no local copy ($($copies -join '; '))"
    }
}

function Test-Leader([string]$build, [int]$port) {
    Write-Rig "---- leader $build"
    $main = New-Instance "lk-main-$build" $build
    $followers = @()
    try {
        foreach ($name in 'Rock', 'Jazz', 'Folk') { Add-Set $main $name 40 }
        Add-Set $main 'Big' 5000
        foreach ($letter in 'A', 'B', 'C', 'D', 'E') { Add-Set $main "Mid $letter" 60 }
        Add-Set $main ('M' + [char]0x00FC + 'sik ' + [char]0x65E5 + [char]0x672C) 12
        if ($builds[$build].Old) { [void](Invoke-Driver $main 'saveconfig' @() 30) }
        Set-Leader $main $port

        foreach ($other in $builds.Keys) {
            $follower = New-Instance "lk-$build-$other" $other
            $follower | Add-Member -NotePropertyName Mine -NotePropertyValue (Mine $follower.Name)
            $followers += $follower
            [void](Add-Playlist $follower 'Mine' @((Mine 'own 1'), (Mine 'own 2')))
            Assert-Rig (Open-UnisonPage $follower) "$($follower.Name): the page opens"
            $done = (Set-PageChoice $follower $idRole $roleFollower) -and (Enter-Address $follower "127.0.0.1:$port")
            Assert-Rig ($done -and (Push-RigApply $follower)) "$($follower.Name): Follower applied"
            Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
        }

        Write-Rig "-- ${build}: the leader is killed 1.5 s after the last follower started its first sync"
        Start-Sleep -Milliseconds 1500
        Restart-Leader $main 'first sync'
        foreach ($follower in $followers) {
            $synced = Wait-RigUntil { (Get-Difference $main $follower) -eq '' } 150
            Assert-Rig $synced "first sync after a leader kill: $($follower.Name) is in step$(if (-not $synced) { ' - ' + (Get-Difference $main $follower) })"
            $follower.Own = @((Get-Lists $follower) | Where-Object { -not $_.Mirror })
            Add-Items $follower (Find-Index $follower 'Rock') @($follower.Mine) '3'
            [void](Get-ConsoleLines $follower -Clear)
        }
        Start-Sleep -Seconds 3
        foreach ($follower in $followers) {
            if ($follower.Name -like '*-1.6.20') { [void](Invoke-Driver $follower 'saveconfig' @() 30) }
            $copies = Get-LocalCopies $follower
            Assert-Rig ($copies.Count -eq 0) "$($follower.Name): its own track in Rock is kept in the mirror"
        }
        Test-All $main $followers 'after the first sync'

        Write-Rig "-- ${build}: killed while idle"
        Restart-Leader $main 'idle'
        Test-All $main $followers 'idle kill'

        Write-Rig "-- ${build}: killed while 5,000 reversed tracks travel to the followers"
        [void](Invoke-Driver $main 'reverse' @("$(Find-Index $main 'Big')") 60)
        Start-Sleep -Milliseconds 2300
        Restart-Leader $main 'transfer'
        Test-All $main $followers 'kill during a transfer'

        Write-Rig "-- ${build}: edits the followers took, then killed 0.3 s after they were in step"
        $edited = [Diagnostics.Stopwatch]::StartNew()
        [void](Invoke-Driver $main 'create' @('New 1'))
        Add-Items $main (Find-Index $main 'New 1') @("file://D:\Music\New\1.flac")
        [void](Invoke-Driver $main 'create' @('New 2'))
        [void](Invoke-Driver $main 'rename' @("$(Find-Index $main 'Mid C')", 'Mid C renamed'))
        Add-Items $main (Find-Index $main 'Mid D') @("file://D:\Music\New\added to D.flac")
        [void](Invoke-Driver $main 'remove' @("$(Find-Index $main 'Mid E')"))
        $took = Wait-RigUntil { @($followers | Where-Object { (Get-Difference $main $_) -ne '' }).Count -eq 0 } 60
        Assert-Rig $took "${build}: every follower took the edits before the kill, $([math]::Round($edited.Elapsed.TotalSeconds, 1)) s after they were made"
        Start-Sleep -Milliseconds 300
        Restart-Leader $main 'after edits the followers took'
        $back = @((Get-Lists $main) | Where-Object { $_.Name -eq 'Mid E' -or $_.Name -eq 'Mid C' } | ForEach-Object { $_.Name })
        Note "${build}: after the kill the leader has $(@((Get-Lists $main)).Count) playlists; back from before the edits: $($back -join ', ')"
        Test-All $main $followers 'kill after edits the followers took'

        Write-Rig "-- ${build}: edits, killed 0.2 s later, before anyone saw them"
        [void](Invoke-Driver $main 'create' @('Quick'))
        [void](Invoke-Driver $main 'remove' @("$(Find-Index $main 'Jazz')"))
        Start-Sleep -Milliseconds 200
        Restart-Leader $main 'right after edits'
        Test-All $main $followers 'kill right after edits'

        Write-Rig "-- ${build}: new playlists saved before the leader gave them ids, then killed"
        foreach ($n in 1, 2, 3) { Add-Set $main "Fresh $n" 5 }
        [void](Invoke-Driver $main 'saveconfig' @() 30)
        $fresh = Wait-RigUntil { @($followers | Where-Object { (Get-Difference $main $_) -ne '' }).Count -eq 0 } 60
        Assert-Rig $fresh "${build}: every follower has the three new playlists before the kill"
        Restart-Leader $main 'fresh ids'
        Test-All $main $followers 'kill after fresh ids'

        Write-Rig "-- ${build}: five kills in a row, one edit each"
        for ($k = 1; $k -le 5; $k++) {
            Add-Items $main (Find-Index $main 'Folk') @("file://D:\Music\Loop\$k.flac")
            Start-Sleep -Milliseconds (400 * $k)
            Restart-Leader $main "loop $k"
            Start-Sleep -Milliseconds 1500
        }
        Test-All $main $followers 'after five kills in a row'

        Close-Rigs (@($main) + $followers)
    } finally {
        foreach ($rig in @($main) + $followers) { Stop-RigHard $rig }
    }
}

try {
    $port = 48201
    foreach ($build in $builds.Keys) {
        if ($Only -and $build -notlike "*$Only*") { continue }
        try {
            Test-Leader $build $port
        } catch {
            Assert-Rig $false "leader $build stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
            Save-RigScreenshot (Join-Path $Out "leaderkill-$build-stopped.png")
            Stop-Leftovers
        }
        $port += 10
    }
} catch {
    Assert-Rig $false "scenario stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
} finally {
    Complete-RigRun $Out
}

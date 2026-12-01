#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [string]$Only = ''
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$idRole = 1101
$idName = 1102
$idPort = 1103
$idKey = 1104
$idStatus = 1106
$idMain = 1109
$idAddress = 1112
$mirrorProperty = '9B526E5C-C5B7-4FE6-B2E7-C4DDFC882998'
$cache = Join-Path $root 'cache'
$bin = Join-Path $root 'build\bin'

function Note($text) { Write-Rig "note: $text" }

function New-TestRig($definition, [string]$name) {
    $rig = New-Rig -Root (Join-Path $root 'rigs') -Name $name -Installer (Join-Path $cache $definition.installer) -Platform $definition.platform
    Add-RigComponent $rig (Join-Path $bin "$($definition.platform)\foo_unison_testdriver.dll")
    Add-RigComponent $rig (Join-Path $bin "$($definition.platform)\foo_unison.dll")
    Assert-Rig ((Start-Rig $rig) -ge 0) "$name started"
    Assert-Rig (Close-RigFirstRunDialog $rig) "${name}: closed the first-run appearance dialog"
    return $rig
}

function Enter-Role($rig, [int]$role, [int]$port, [string]$address) {
    $done = (Set-PageChoice $rig $idRole $role)
    if ($role -eq 1) { $done = (Set-PageText $rig $idPort "$port") -and $done }
    if ($role -eq 2) {
        $done = (Set-PageChoice $rig $idMain 0) -and $done
        $done = (Set-PageText $rig $idAddress $address) -and $done
    }
    return ($done -and (Push-RigApply $rig))
}

function Set-Role($rig, [int]$role, [int]$port, [string]$address) {
    Assert-Rig (Open-UnisonPage $rig) "$($rig.Name): the Unison page opens"
    Assert-Rig (Enter-Role $rig $role $port $address) "$($rig.Name): role $role applied"
}

function Read-Lists([string[]]$lines) {
    $lists = New-Object System.Collections.Generic.List[object]
    $current = $null
    foreach ($line in $lines) {
        if ($line.StartsWith("P`t")) {
            $parts = $line -split "`t"
            $current = [pscustomobject]@{ Name = $parts[2]; Flags = $parts[4]; Mirror = $false; Entries = New-Object System.Collections.Generic.List[string] }
            $lists.Add($current)
        } elseif ($line.StartsWith("X`t") -and $current) {
            $current.Mirror = $true
        } elseif ($line.StartsWith("E`t") -and $current) {
            $current.Entries.Add($line)
        }
    }
    return ,$lists.ToArray()
}

function Get-Lists($rig) {
    return ,(Read-Lists (Invoke-Driver $rig 'dump' @($mirrorProperty) 120))
}

function Wait-Synced($main, $follower, [double]$seconds) {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $shared = Get-Lists $main
    $difference = 'not compared'
    while ($watch.Elapsed.TotalSeconds -lt $seconds) {
        $difference = Get-RigFollowerDifference -Shared $shared -Own $follower.Own -Lists (Get-Lists $follower) -OwnMayBeAdopted
        if ($difference -eq '') { return '' }
        Start-Sleep -Milliseconds 300
    }
    return $difference
}

function Show-Difference([string]$difference) {
    if ($difference) { return " - $difference" }
    return ''
}

function Add-Lists($rig, [int]$playlists, [int]$each) {
    for ($p = 0; $p -lt $playlists; $p++) {
        $file = Join-Path $Out "$($rig.Name)-list.txt"
        $lines = for ($i = 0; $i -lt $each; $i++) { 'file://D:\Music\Set {0:D2}\Disc {1}\{2:D5} Song {3:D7}.flac' -f $p, ($i % 9 + 1), ($i + 1), ($p * 100000 + $i) }
        [IO.File]::WriteAllLines($file, [string[]]$lines, (New-Object Text.UTF8Encoding $false))
        $index = (Invoke-Driver $rig 'create' @(('Set {0:D2}' -f $p)))[0]
        [void](Invoke-Driver $rig 'additemsfile' @($index, 'end', $file) 120)
    }
}

function Get-Counts($rig) {
    $process = Get-Process -Id $rig.Process.Id
    return [pscustomobject]@{ Threads = $process.Threads.Count; Handles = $process.HandleCount }
}

function Test-Host($definition, [int]$port) {
    Write-Rig "---- $($definition.name)"
    $bare = New-Rig -Root (Join-Path $root 'rigs') -Name "threads-bare-$($definition.name)" -Installer (Join-Path $cache $definition.installer) -Platform $definition.platform
    Add-RigComponent $bare (Join-Path (Join-Path $bin $definition.platform) 'foo_unison_testdriver.dll')
    Assert-Rig ((Start-Rig $bare) -ge 0) 'a foobar2000 without the component started'
    Assert-Rig (Close-RigFirstRunDialog $bare) 'closed its first-run appearance dialog'
    Add-Lists $bare 6 20000
    [void](Invoke-Driver $bare 'reverse' @('4') 60)
    Start-Sleep -Milliseconds 2300
    $control = Stop-Rig $bare
    Note "$($definition.name): without the component, closing 2.3 s after reversing 20,000 tracks takes $($control.Milliseconds) ms"
    $main = New-TestRig $definition "threads-main-$($definition.name)"
    $follower = New-TestRig $definition "threads-follower-$($definition.name)"
    try {
        Add-Lists $main 6 20000
        Note "$($definition.name): the leader holds 6 playlists of 20,000 entries"

        Assert-Rig (Open-UnisonPage $main) 'the page opens'
        Assert-Rig (Enter-Role $main 1 $port '') 'main role applied'
        Assert-Rig (Wait-RigUntil { (Get-PageText $main $idStatus) -like "Listening on port $port.*" } 30) "listening: '$(Get-PageText $main $idStatus)'"
        $before = Get-Counts $main
        $roles = @(0, 1, 2, 1, 0, 2, 0, 1, 2, 0, 1, 2, 1, 0, 2, 1, 0, 1, 2, 0, 1, 2, 0, 2)
        $watch = [Diagnostics.Stopwatch]::StartNew()
        $switched = $true
        foreach ($role in $roles) { $switched = (Enter-Role $main $role $port "127.0.0.1:$($port + 5)") -and $switched }
        Assert-Rig $switched "the role was switched $($roles.Count) times in $([math]::Round($watch.Elapsed.TotalSeconds, 1)) s"
        $answer = Invoke-Driver $main 'info' @() 10
        Assert-Rig ($answer.Count -gt 0) 'foobar2000 still answers after the switching'
        Assert-Rig (Enter-Role $main 1 $port '') 'main role applied again'
        Assert-Rig (Wait-RigUntil { (Get-PageText $main $idStatus) -like "Listening on port $port.*" } 30) "listening again on the same port: '$(Get-PageText $main $idStatus)'"
        Start-Sleep -Seconds 3
        $middle = Get-Counts $main
        Note "$($definition.name): the first $($roles.Count) switches took threads from $($before.Threads) to $($middle.Threads) and handles from $($before.Handles) to $($middle.Handles); the second round below must add nothing that stays"
        $watch = [Diagnostics.Stopwatch]::StartNew()
        $switched = $true
        foreach ($role in $roles) { $switched = (Enter-Role $main $role $port "127.0.0.1:$($port + 5)") -and $switched }
        Assert-Rig $switched "the role was switched $($roles.Count) times more in $([math]::Round($watch.Elapsed.TotalSeconds, 1)) s"
        Assert-Rig (Enter-Role $main 1 $port '') 'main role applied once more'
        Assert-Rig (Wait-RigUntil { (Get-PageText $main $idStatus) -like "Listening on port $port.*" } 30) "listening once more on the same port: '$(Get-PageText $main $idStatus)'"
        $script:counts = $middle
        $settled = Wait-RigUntil { $script:counts = Get-Counts $main; $script:counts.Threads -le $middle.Threads -and $script:counts.Handles -lt $middle.Handles + $roles.Count } 15
        Assert-Rig $settled "a second round of $($roles.Count) role switches leaves no thread behind and fewer handles than one per switch (threads $($middle.Threads) then $($script:counts.Threads), handles $($middle.Handles) then $($script:counts.Handles))"
        Assert-Rig (Close-UnisonPage $main) "$($main.Name): the page closes"

        $stallFile = Join-Path $Out "$($definition.name)-stall.txt"
        $staller = Start-Client @('stall', '127.0.0.1', "$port", '120') $stallFile
        Assert-Rig (Wait-RigUntil { (Test-Path $stallFile) -and @((Read-RigLines $stallFile) | Where-Object { $_ -like "asked`t*" }).Count -eq 1 } 20) 'a client asked for a 20,000-entry playlist and stopped reading'
        Start-Sleep -Seconds 2
        $fetchers = @(1..3 | ForEach-Object { Start-Client @('fetch', '127.0.0.1', "$port", (Join-Path $Out "$($definition.name)-fetch-$_.txt")) (Join-Path $Out "$($definition.name)-fetch-$_.out") })
        Start-Sleep -Milliseconds 400
        $stopped = Stop-Rig $main
        Assert-Rig ($stopped.Clean -and $stopped.Milliseconds -lt 4000) "the leader closes cleanly with one stalled client and three in the middle of fetching ($($stopped.Milliseconds) ms, exit code $($stopped.ExitCode))"
        foreach ($client in (@($staller) + $fetchers)) { if (-not $client.HasExited) { $client.Kill() } }
        Assert-Rig ((Get-RigCrashReports $main).Count -eq 0) 'the leader wrote no crash report'

        Assert-Rig ((Start-Rig $main) -ge 0) 'the leader started again'
        Assert-Rig (Open-UnisonPage $main) 'the page opens'
        Assert-Rig (Wait-RigUntil { (Get-PageText $main $idStatus) -like "Listening on port $port.*" } 30) "the main role is back after the restart: '$(Get-PageText $main $idStatus)'"
        Assert-Rig (Close-UnisonPage $main) "$($main.Name): the page closes"

        $follower | Add-Member -NotePropertyName Own -NotePropertyValue (Get-Lists $follower) -Force
        Set-Role $follower 2 0 "127.0.0.1:$port"
        Start-Sleep -Milliseconds 700
        $stopped = Stop-Rig $follower
        Assert-Rig ($stopped.Clean -and $stopped.Milliseconds -lt ($control.Milliseconds + 1500)) "a follower closed in the middle of its first sync closes cleanly ($($stopped.Milliseconds) ms; without the component a close after a 20,000-track change takes $($control.Milliseconds) ms; exit code $($stopped.ExitCode))"
        Assert-Rig ((Start-Rig $follower) -ge 0) 'the follower started again'
        $synced = Wait-Synced $main $follower 120
        Assert-Rig ($synced -eq '') "after the restart the follower finishes the sync: its mirrors are the leader's playlists, none twice, and no playlist of its own appeared or went missing$(Show-Difference $synced)"

        [void](Invoke-Driver $main 'reverse' @('0') 60)
        [void](Invoke-Driver $main 'reverse' @('1') 60)
        [void](Invoke-Driver $main 'reverse' @('2') 60)
        Start-Sleep -Milliseconds 2600
        Stop-RigHard $follower
        Assert-Rig ((Start-Rig $follower) -ge 0) 'the follower started after being killed in the middle of an update'
        $synced = Wait-Synced $main $follower 120
        Assert-Rig ($synced -eq '') "after the kill the follower is brought in step again: its mirrors are the leader's playlists, none twice, and no playlist of its own appeared or went missing$(Show-Difference $synced)"

        [void](Invoke-Driver $follower 'modalbox' @('9000'))
        Start-Sleep -Seconds 1
        [void](Invoke-Driver $main 'reverse' @('3') 60)
        $whileOpen = Wait-Synced $main $follower 7
        Note "$($definition.name): with a message box open on the follower, an update of 20,000 entries $(if ($whileOpen -eq '') { 'was applied while the box was open' } else { 'was not applied while the box was open' }); either is allowed (plan 12 lets a refused call wait for the box), the next check needs it applied within 40 s"
        $synced = Wait-Synced $main $follower 40
        Assert-Rig ($synced -eq '') "an update that arrives while a message box is open is applied$(Show-Difference $synced)"

        Start-Sleep -Seconds 3
        $id = [uint32]$follower.Process.Id
        $posted = [RigWindows]::Post($id, 'foobar2000 v', 0x0112, 0xF100, 0x66)
        Start-Sleep -Milliseconds 800
        Assert-Rig ($posted -and [RigWindows]::CountClass($id, '#32768') -gt 0) "a menu is open on the follower ($([RigWindows]::CountClass($id, '#32768')))"
        [void](Invoke-Driver $main 'reverse' @('2') 60)
        $whileMenu = Wait-Synced $main $follower 15
        $menuStill = [RigWindows]::CountClass($id, '#32768') -gt 0
        Assert-Rig ($whileMenu -eq '' -and $menuStill) "an update of 20,000 entries is applied while a menu is open on the follower (menu still open: $menuStill)$(Show-Difference $whileMenu)"
        foreach ($press in 1, 2) {
            [void][RigWindows]::Post($id, 'foobar2000 v', 0x0100, 0x1B, 0)
            [void][RigWindows]::Post($id, 'foobar2000 v', 0x0101, 0x1B, 0)
            Start-Sleep -Milliseconds 300
        }
        Assert-Rig ([RigWindows]::CountClass($id, '#32768') -eq 0) 'the menu closed'

        $transferAt = Get-Date
        [void](Invoke-Driver $main 'reverse' @('4') 60)
        Start-Sleep -Milliseconds 2300
        $stopped = Stop-Rig $main
        Assert-Rig ($stopped.Clean -and $stopped.Milliseconds -lt ($control.Milliseconds + 1500)) "the leader closes cleanly while a follower is being updated ($($stopped.Milliseconds) ms against $($control.Milliseconds) ms without the component, exit code $($stopped.ExitCode))"
        Start-Sleep -Seconds 2
        Assert-Rig (-not $follower.Process.HasExited) 'the follower keeps running'
        $stopped = Stop-Rig $follower
        Assert-Rig ($stopped.Clean -and $stopped.Milliseconds -lt 4000) "the follower closes cleanly while it looks for its leader ($($stopped.Milliseconds) ms, exit code $($stopped.ExitCode))"
        foreach ($rig in @($main, $follower)) { Assert-Rig ((Get-RigCrashReports $rig).Count -eq 0) "$($rig.Name): no crash report" }
    } finally {
        Stop-RigHard $main
        Stop-RigHard $follower
    }
}

try {
    $definitions = @(
        @{ name = '1.6.20'; installer = 'foobar2000_v1.6.20.exe'; platform = 'Win32' },
        @{ name = '2.26.3-x64'; installer = 'foobar2000-x64_v2.26.3.exe'; platform = 'x64' },
        @{ name = '2.26.3-x86'; installer = 'foobar2000_v2.26.3.exe'; platform = 'Win32' }
    )
    $port = 47931
    foreach ($definition in $definitions) {
        if ($Only -and $definition.name -notlike "*$Only*") { continue }
        try {
            Test-Host $definition $port
        } catch {
            Assert-Rig $false "$($definition.name) stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
            Save-RigScreenshot (Join-Path $Out "threads-$($definition.name)-stopped.png")
            Get-Process foobar2000 -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith((Join-Path $root 'rigs')) } | Stop-Process -Force
        }
        $port += 10
    }
} catch {
    Assert-Rig $false "scenario stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
} finally {
    Complete-RigRun $Out
}

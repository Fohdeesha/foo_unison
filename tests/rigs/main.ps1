#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [string]$Only = ''
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

function Set-Role($rig, [int]$role, [string]$name, [int]$port, [string]$key) {
    Assert-Rig (Open-UnisonPage $rig) 'the Unison page opens'
    $done = (Set-PageChoice $rig $idRole $role)
    if ($name) { $done = (Set-PageText $rig $idName $name) -and $done }
    if ($role -eq $roleLeader) { $done = (Set-PageText $rig $idPort "$port") -and $done }
    $done = (Set-PageText $rig $idKey $key) -and $done
    Assert-Rig $done "role $role, name '$name', port $port, key '$key' entered"
    Assert-Rig (Push-RigApply $rig) 'Apply pressed'
}

function Get-Expected($rig) {
    return ,@((Get-Lists $rig) | Where-Object { $_.Flags -notmatch 'u' -and $ignored -notcontains $_.Name.ToLowerInvariant() })
}

function Test-Fetch($rig, [int]$port, [string]$label, [string]$key = '') {
    $file = Join-Path $Out "fetch-$($rig.Name)-$label.txt"
    $arguments = @('fetch', '127.0.0.1', "$port", $file)
    if ($key) { $arguments += $key }
    $result = Invoke-Client $arguments
    $line = @($result | Where-Object { $_ -like "result`t*" })[0]
    Assert-Rig ($line -like "result`tok*") "${label}: the client fetched every playlist ($($line -replace "`t", ' '))"
    if ($line -notlike "result`tok*") { return $null }
    $expected = Get-Expected $rig
    $actual = Read-Lists ([IO.File]::ReadAllLines($file))
    $difference = Compare-DumpPlaylists $expected $actual
    Assert-Rig ($difference -eq '') "${label}: what the client received is what foobar2000 holds ($($expected.Count) playlists)$(if ($difference) { ': ' + $difference })"
    return [pscustomobject]@{ Lines = $result; Playlists = $actual; Result = $line }
}

function Test-MainRig([string]$build, [int]$port) {
    $label = "main-$build"
    Write-Rig "---- $label"
    $rig = New-Instance $label $build

    $before = Find-Leaders 700
    Assert-Rig ($before.Count -eq 0) "with the role off nothing answers a discovery query on this run's port $(Get-RigDiscoveryPort) ($($before -join ' | ' -replace "`t", ' '))"
    $refused = Invoke-Client @('fetch', '127.0.0.1', "$port", (Join-Path $Out 'never.txt'))
    Assert-Rig (($refused -join ' ') -like '*no connection*') 'with the role off nothing listens on the port'

    Add-SampleSet $rig

    Set-Role $rig $roleLeader "Main $label" $port ''
    $listening = Wait-RigUntil { (Get-Status $rig) -like ($say.Listening -f $port) } 20
    Assert-Rig $listening "the page says it is listening: '$(Get-Status $rig)'"
    Save-RigScreenshot (Join-Path $Out "$label-page-main.png")
    Assert-Rig ((Get-Status $rig) -like ($say.FollowersShared -f 0, 7)) "status counts 7 shared playlists and no followers: '$(Get-Status $rig)'"

    $answers = Find-Leaders
    Assert-Rig ($answers.Count -eq 1) "one answer to a discovery broadcast ($($answers -join ' | ' -replace "`t", ' '))"
    if ($answers.Count -eq 1) {
        $parts = $answers[0] -split "`t"
        Assert-Rig ($parts[2] -eq "$port" -and $parts[5] -eq 'nonce-ok' -and $parts[6] -eq "Main $label" -and $parts[4] -eq '0') 'the answer carries the port, the name, the echoed number and no key flag'
    }

    $first = Test-Fetch $rig $port 'first'
    if ($first) { Note "${label}: $($first.Result -replace "`t", ' ')" }
    Assert-Rig ((Get-Status $rig) -like ($say.Followers -f 0)) 'the client is no longer counted after it left'

    $lines = Invoke-Driver $rig 'list' @($leaderIdProperty)
    $withId = @()
    for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i].StartsWith("X`t")) { $withId += ($lines[$i - 1] -split "`t")[2] } }
    Assert-Rig ($withId.Count -eq 7 -and $withId -notcontains 'Selection' -and $withId -notcontains 'Smart') "ids were written to the 7 shared playlists and not to Selection or the autoplaylist ($($withId -join ', '))"

    $watchFile = Join-Path $Out "$label-watch.txt"
    $watcher = Start-Client @('watch', '127.0.0.1', "$port", '75') $watchFile
    Start-Sleep -Seconds 5
    Assert-Rig ((Get-Status $rig) -like ($say.FollowerNamed -f 'Unison test client')) "the page names the connected follower: '$(Get-Status $rig)'"
    $rock = Find-Index $rig 'Rock'
    $editAt = Get-Date
    Add-Items $rig $rock @('file://D:\Music\Rock\04.flac')
    $seen = Wait-RigUntil { @((Read-RigLines $watchFile) | Where-Object { $_ -like "manifest`t*" }).Count -ge 2 } 15
    $delay = [math]::Round(((Get-Date) - $editAt).TotalSeconds, 1)
    Assert-Rig ($seen -and $delay -ge 1.8 -and $delay -le 4.0) "a follower hears of an edit about two seconds later ($delay s)"

    $editAt = Get-Date
    foreach ($n in 1..40) {
        Add-Items $rig $rock @("file://D:\Music\Rock\burst $n.flac")
        Start-Sleep -Milliseconds 250
    }
    Start-Sleep -Seconds 4
    $manifests = @((Read-RigLines $watchFile) | Where-Object { $_ -like "manifest`t*" })
    Note "${label}: 40 edits over 12 s produced $($manifests.Count - 2) lists; times (ms since the watcher started): $(($manifests | ForEach-Object { ($_ -split "`t")[1] }) -join ', ')"
    Assert-Rig ($manifests.Count -ge 3 -and $manifests.Count -le 5) "steady editing is announced at most every 10 s, not per edit ($($manifests.Count - 2) lists for 40 edits)"

    $twin = Find-Index $rig 'Twin'
    [void](Invoke-Driver $rig 'rename' @("$twin", 'Twin renamed'))
    [void](Invoke-Driver $rig 'remove' @("$(Find-Index $rig 'Empty')"))
    [void](Add-Playlist $rig 'Late' @('file://D:\Music\Late\1.flac'))
    [void](Invoke-Driver $rig 'reverse' @("$(Find-Index $rig 'Big')") 60)
    [void](Invoke-Driver $rig 'moveplaylist' @("$(Find-Index $rig 'Late')", '0'))
    Start-Sleep -Seconds 4
    $second = Test-Fetch $rig $port 'after-edits'
    if ($first -and $second) {
        $firstRock = @($first.Playlists | Where-Object { $_.Name -eq 'Rock' })[0].Extra[0]
        $secondRock = @($second.Playlists | Where-Object { $_.Name -eq 'Rock' })[0].Extra[0]
        $firstTwin = @($first.Playlists | Where-Object { $_.Name -eq 'Twin' })[0].Extra[0]
        $renamed = @($second.Playlists | Where-Object { $_.Name -eq 'Twin renamed' })[0].Extra[0]
        Assert-Rig ($firstRock -eq $secondRock -and $firstTwin -eq $renamed) 'a playlist keeps its id through edits and a rename'
        Assert-Rig ($second.Playlists[0].Name -eq 'Late') 'the list follows the tab order'
    }

    Note "${label}: waiting for the idle traffic count"
    $watcher.WaitForExit(90000) | Out-Null
    $watchResult = @((Read-RigLines $watchFile) | Where-Object { $_ -like "result`t*" })
    Assert-Rig ($watchResult.Count -eq 1 -and $watchResult[0] -like "result`tstill connected*") "the watching client stayed connected for 75 s ($($watchResult -join '' -replace "`t", ' '))"

    foreach ($kind in 'garbage', 'oversized', 'unknown-type', 'early-get') {
        $abuse = Invoke-Client @('abuse', '127.0.0.1', "$port", $kind)
        Assert-Rig ((Get-ClientValue $abuse 'closed_by_server') -eq '1' -and [int](Get-ClientValue $abuse 'after_ms') -lt 3000) "${kind}: the connection is closed at once ($($abuse -join ' ' -replace "`t", ' '))"
    }
    $version = Invoke-Client @('abuse', '127.0.0.1', "$port", 'wrong-version')
    Assert-Rig ((Get-ClientValue $version 'closed_by_server') -eq '1' -and (Get-ClientValue $version 'frames_back') -eq '1,4:1') "another protocol version is refused with reason 1 ($($version -join ' ' -replace "`t", ' '))"
    $paused = Invoke-Client @('abuse', '127.0.0.1', "$port", 'silent')
    Assert-Rig ((Get-ClientValue $paused 'closed_by_server') -eq '1' -and [int](Get-ClientValue $paused 'after_ms') -lt 1000) "right after that refusal the address is turned away for a moment, as after a wrong key ($($paused -join ' ' -replace "`t", ' '))"
    Start-Sleep -Seconds 3
    foreach ($kind in 'silent', 'half-hello') {
        $abuse = Invoke-Client @('abuse', '127.0.0.1', "$port", $kind)
        $after = [int](Get-ClientValue $abuse 'after_ms')
        Assert-Rig ((Get-ClientValue $abuse 'closed_by_server') -eq '1' -and $after -ge 9500 -and $after -le 13000) "${kind}: dropped after ten seconds ($after ms)"
    }
    $flood = Invoke-Client @('abuse', '127.0.0.1', "$port", 'flood')
    Assert-Rig ((Get-ClientValue $flood 'server_stopped_taking') -eq '1') "a client that floods and never reads is cut off ($($flood -join ' ' -replace "`t", ' '))"
    Start-Sleep -Seconds 3
    $sameAddress = Invoke-Client @('crowd', '127.0.0.1', "$port", '5')
    Assert-Rig ((Get-ClientValue $sameAddress 'accepted') -eq '4') "four followers from one address are accepted ($(@($sameAddress | Select-Object -Last 2) -join ' | ' -replace "`t", ' '))"
    $fifth = @($sameAddress | Where-Object { $_ -like "connection`t5`t*" })
    Assert-Rig ($fifth.Count -eq 1 -and $fifth[0] -ceq "connection`t5`tthe connection was closed by the other side") "the fifth from that address is turned away before any greeting ($($fifth -join '' -replace "`t", ' '))"
    Start-Sleep -Seconds 3
    $sources = [string[]]@(11..27 | ForEach-Object { "127.0.0.$_" })
    $relay = [RigRelay]::new('127.0.0.1', $port, $sources)
    try {
        $crowd = Invoke-Client @('crowd', '127.0.0.1', "$($relay.Port)", '17')
        $relayed = $relay.Connections
    } finally {
        $relay.Dispose()
    }
    Assert-Rig ($relayed -eq 17) "seventeen followers came from seventeen addresses, 127.0.0.11 to 127.0.0.27 ($relayed relayed)"
    Assert-Rig ((Get-ClientValue $crowd 'accepted') -eq '16') "sixteen followers are accepted and the seventeenth is not ($(@($crowd | Select-Object -Last 2) -join ' | ' -replace "`t", ' '))"
    Assert-Rig (@($crowd | Where-Object { $_ -like "connection`t17`t*no room*" }).Count -eq 1) 'the seventeenth is told there is no room'
    Start-Sleep -Seconds 3
    $third = Test-Fetch $rig $port 'after-abuse'
    Assert-Rig (-not $rig.Process.HasExited) 'foobar2000 is still running after all of that'

    Set-Role $rig $roleLeader "Main $label" $port 'open sesame'
    Start-Sleep -Seconds 2
    $discoverKey = Find-Leaders
    Assert-Rig ($discoverKey.Count -eq 1 -and ($discoverKey[0] -split "`t")[4] -eq '1') 'discovery says a key is needed'
    $noKey = Invoke-Client @('fetch', '127.0.0.1', "$port", (Join-Path $Out 'never.txt'))
    Assert-Rig (($noKey -join ' ') -like '*refused the network key*') "without the key the client is refused ($($noKey -join ' ' -replace "`t", ' '))"
    Start-Sleep -Milliseconds 1500
    $wrongKey = Invoke-Client @('crowd', '127.0.0.1', "$port", '2', 'open sesam')
    $wrongAt = [Diagnostics.Stopwatch]::StartNew()
    $firstTry = @($wrongKey | Where-Object { $_ -like "connection`t1`t*" })
    $secondTry = @($wrongKey | Where-Object { $_ -like "connection`t2`t*" })
    Assert-Rig ($firstTry.Count -eq 1 -and $firstTry[0] -like '*refused the network key*') "1.5 s after the first refusal, a wrong key is refused with the key message ($($firstTry -join '' -replace "`t", ' '))"
    Assert-Rig ($secondTry.Count -eq 1 -and $secondTry[0] -ceq "connection`t2`tthe connection was closed by the other side") "a second try straight after the wrong key is turned away before any greeting ($($secondTry -join '' -replace "`t", ' '))"
    Start-Sleep -Milliseconds 1100
    $early = Invoke-Client @('crowd', '127.0.0.1', "$port", '1', 'open sesame')
    $earlyAfter = [math]::Round($wrongAt.Elapsed.TotalSeconds, 2)
    $earlyTry = @($early | Where-Object { $_ -like "connection`t1`t*" })
    Assert-Rig ($earlyTry.Count -eq 1 -and $earlyTry[0] -ceq "connection`t1`tthe connection was closed by the other side") "the right key $earlyAfter s after the second wrong key is still turned away: the pause doubled from 1 s to 2 s ($($earlyTry -join '' -replace "`t", ' '))"
    Start-Sleep -Milliseconds ([math]::Max(0, 2600 - [int]$wrongAt.ElapsedMilliseconds))
    [void](Test-Fetch $rig $port 'with-key' 'open sesame')

    $blocker = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Any), ($port + 1)
    $blocker.ExclusiveAddressUse = $true
    $blocker.Start()
    Set-Role $rig $roleLeader "Main $label" ($port + 1) ''
    $blocked = Wait-RigUntil { (Get-Status $rig) -like $say.PortTaken } 15
    Add-ExpectedLine $rig 'cannot serve followers'
    Assert-Rig $blocked "a taken port is reported: '$(Get-Status $rig)'"
    Save-RigScreenshot (Join-Path $Out "$label-page-port-in-use.png")
    Assert-Rig (-not $rig.Process.HasExited) 'foobar2000 keeps running with the port taken'
    $blocker.Stop()
    $recovered = Wait-RigUntil { (Get-Status $rig) -like ($say.Listening -f ($port + 1)) } 40
    Assert-Rig $recovered "once the port is free it listens by itself within 30 s: '$(Get-Status $rig)'"
    [void](Test-Fetch $rig ($port + 1) 'other-port')

    Set-Role $rig $roleOff '' $port ''
    Start-Sleep -Seconds 1
    Assert-Rig ((Get-Status $rig) -like $say.Off) "role off: '$(Get-Status $rig)'"
    $offFetch = Invoke-Client @('fetch', '127.0.0.1', "$($port + 1)", (Join-Path $Out 'never.txt'))
    Assert-Rig (($offFetch -join ' ') -like '*no connection*') 'after switching off nothing listens'

    Set-Role $rig $roleLeader "Main $label" $port ''
    Assert-Rig (Close-UnisonPage $rig) 'page closed'
    Start-Sleep -Seconds 3
    $keeper = Start-Client @('watch', '127.0.0.1', "$port", '30') (Join-Path $Out "$label-keeper.txt")
    Start-Sleep -Seconds 3
    $stopped = Stop-Rig $rig
    Assert-Rig ($stopped.Clean -and $stopped.Milliseconds -lt 4000) "with a follower connected foobar2000 closes cleanly ($($stopped.Milliseconds) ms, exit code $($stopped.ExitCode))"
    $keeper.WaitForExit(8000) | Out-Null
    $keeperResult = @([IO.File]::ReadAllLines((Join-Path $Out "$label-keeper.txt")) | Where-Object { $_ -like "result`t*" })
    Assert-Rig ($keeperResult.Count -eq 1 -and $keeperResult[0] -like '*closed the connection*') "the follower is told goodbye ($($keeperResult -join '' -replace "`t", ' '))"

    Assert-Rig ((Start-Rig $rig) -ge 0) 'started again'
    Start-Sleep -Seconds 3
    $fourth = Test-Fetch $rig $port 'after-restart'
    if ($second -and $fourth) {
        $idsBefore = ($second.Playlists | ForEach-Object { $_.Extra[0] }) -join ','
        $idsAfter = ($fourth.Playlists | ForEach-Object { $_.Extra[0] }) -join ','
        Assert-Rig ($idsBefore -eq $idsAfter) 'the role and every playlist id survive a restart'
    }
    $stopped = Stop-Rig $rig
    Assert-Rig $stopped.Clean "closed with exit code $($stopped.ExitCode)"
    Assert-NoCrash $rig
}

try {
    $port = $productPort
    foreach ($build in $builds.Keys) {
        if ($Only -and $build -notlike "*$Only*") { continue }
        try {
            Test-MainRig $build $port
        } catch {
            Assert-Rig $false "$build stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
            Save-RigScreenshot (Join-Path $Out "main-$build-stopped.png")
            Stop-Leftovers
        }
        $port += 10
    }
} catch {
    Assert-Rig $false "scenario stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
} finally {
    Complete-RigRun $Out
}

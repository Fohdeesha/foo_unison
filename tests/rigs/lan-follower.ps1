#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [Parameter(Mandatory = $true)][string]$MainAddress,
    [int]$Port = 47816,
    [switch]$Blocked
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out -PortName 'lan' -Peers @($MainAddress)

function Show-Answers($answers) {
    return ($answers -join ' | ' -replace "`t", ' ')
}

$rigs = @()
try {
    if ($Blocked) {
        $answers = Find-Leaders 1500
        Assert-Rig ($answers.Count -eq 0) "with the leader's firewall closed, a broadcast from $env:COMPUTERNAME gets no answer ($(Show-Answers $answers))"
        foreach ($build in '1.6.20', '2.26.3-x64') {
            $rig = New-Instance "lan-follower-$build" $build
            $rigs += $rig
            Assert-Rig (Open-UnisonPage $rig) "$($rig.Name): the Unison page opens"
            Assert-Rig (Set-PageChoice $rig $idRole $roleFollower) "$($rig.Name): follower role chosen"
            Start-Sleep -Seconds 6
            Assert-Rig ((Get-PageChoices $rig $idMain).Count -eq 1) "$($rig.Name): the search lists no leader: '$(Get-Status $rig)'"
            Save-RigWindowShot $rig $titlePage (Join-Path $Out "$($rig.Name)-search-blocked.png")
            Assert-Rig ((Set-PageText $rig $idAddress "${MainAddress}:$Port") -and (Push-RigApply $rig)) "$($rig.Name): the leader's address typed in, Apply"
            $explained = Wait-RigUntil { (Get-Status $rig) -like $say.NotConnected } 40
            Assert-Rig $explained "$($rig.Name): the page says it cannot reach the leader: '$(Get-Status $rig)'"
            Save-RigWindowShot $rig $titlePage (Join-Path $Out "$($rig.Name)-not-connected.png")
            Assert-Rig (Close-UnisonPage $rig) "$($rig.Name): the page closes"
            $stopped = Stop-Rig $rig
            Assert-Rig $stopped.Clean "$($rig.Name) closes cleanly while it cannot reach the leader ($($stopped.Milliseconds) ms, exit code $($stopped.ExitCode))"
        }
        return
    }
    $answers = Find-Leaders 1500
    Assert-Rig ($answers.Count -ge 1 -and ($answers[0] -split "`t")[1] -eq $MainAddress) "a broadcast from $env:COMPUTERNAME is answered by the leader at ${MainAddress}: $(Show-Answers $answers)"

    foreach ($build in '1.6.20', '2.26.3-x64') {
        $rig = New-Instance "lan-follower-$build" $build
        $rigs += $rig
        [void](Add-Playlist $rig 'Mine' @('file://D:\Music\Follower\mine 1.flac', 'file://D:\Music\Follower\mine 2.flac'))
        $rig.Own = Get-Lists $rig

        Assert-Rig (Open-UnisonPage $rig) "$($rig.Name): the Unison page opens"
        Assert-Rig ((Set-PageChoice $rig $idRole $roleFollower) -and (Set-PageText $rig $idName "Follower $build on $env:COMPUTERNAME")) "$($rig.Name): follower role chosen"
        if (-not (Wait-RigUntil { (Get-PageChoices $rig $idMain).Count -ge 2 } 6)) { [void](Push-PageButton $rig $idSearch) }
        $label = Select-RigLeader $rig 'Main on *' 8
        Assert-Rig ($label -like 'Main on *') "$($rig.Name): the search lists the leader of this test, picked by its name: '$label'"
        $address = Get-PageText $rig $idAddress
        Assert-Rig ($address -eq "${MainAddress}:$Port") "$($rig.Name): the address box was filled in from the search: '$address'"
        Assert-Rig (Push-RigApply $rig) "$($rig.Name): Apply pressed"
        $connected = Wait-RigUntil { (Get-Status $rig) -like ($say.ConnectedTo -f 'Main on *') } 30
        Assert-Rig $connected "$($rig.Name): connected: '$(Get-Status $rig)'"
        Assert-Rig (Close-UnisonPage $rig) "$($rig.Name): the page closes"
    }

    $watch = [Diagnostics.Stopwatch]::StartNew()
    $seen = @{}
    $inStep = $false
    $difference = 'never compared'
    $longestRound = 0
    $rounds = 0
    while ($watch.Elapsed.TotalSeconds -lt 420 -and -not $inStep) {
        Start-Sleep -Seconds 2
        $roundStarted = $watch.Elapsed.TotalSeconds
        $truth = Get-SharedLists $MainAddress $Port
        if (-not $truth) { $difference = 'the leader could not be read'; continue }
        $phases = @($truth | Where-Object { $_.Name -like 'Phase ?' }).Count
        $all = $true
        foreach ($rig in $rigs) {
            $lists = Get-Lists $rig
            foreach ($list in @($lists | Where-Object { $_.Mirror })) {
                $mark = "$($rig.Name)|$($list.Name)"
                if ($list.Name -like 'Phase ?' -and -not $seen.ContainsKey($mark)) {
                    $seen[$mark] = $true
                    Note "$($rig.Name) shows '$($list.Name)' at $(Get-Date -Format 'HH:mm:ss.fff')"
                }
            }
            $rigDifference = Get-RigFollowerDifference -Shared $truth -Own $rig.Own -Lists $lists -OwnMayBeAdopted
            if ($rigDifference) {
                $all = $false
                $difference = "$($rig.Name) against the leader's $($truth.Count) playlists: $rigDifference"
            }
        }
        if ($all -and $phases -eq 6) { $inStep = $true }
        $rounds++
        $longestRound = [math]::Max($longestRound, $watch.Elapsed.TotalSeconds - $roundStarted)
    }
    Note ("{0} comparison rounds, the longest {1:N1} s: a phase is seen at most that long plus 2 s after the follower has it" -f $rounds, $longestRound)
    Assert-Rig $inStep "both followers hold exactly what the leader shares after its six rounds of edits, none twice, and besides the mirrors only their own playlists ($([math]::Round($watch.Elapsed.TotalSeconds)) s)$(if (-not $inStep) { ': ' + $difference })"
    foreach ($rig in $rigs) {
        $own = Find-Lists $rig 'Mine' 'own'
        Assert-Rig ($own.Count -eq 1 -and $own[0].Paths.Count -eq 2) "$($rig.Name): its own playlist is untouched"
    }
    Close-Rigs $rigs
} catch {
    Assert-Rig $false "scenario stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
} finally {
    Complete-RigRun $Out
}

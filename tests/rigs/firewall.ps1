#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [Parameter(Mandatory = $true)][string]$State,
    [string]$Only = ''
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$alertTitle = 'Windows Security Alert'

function Get-OddDialogs($rig) {
    return ,@((Get-RigDialogTitles $rig) | Where-Object { $_ -notlike "$titlePage*" })
}

function New-Role([string]$build, [string]$role, [bool]$component) {
    $rig = New-Instance "fw-$State-$build-$role" $build -Plain
    if (-not $component) { return $rig }
    if (-not (Install-UnisonPackage $rig $rig.Name)) { throw "$($rig.Name) did not come back after installing" }
    $listed = @((Invoke-Driver $rig 'components') | Where-Object { $_ -like "foo_unison`t*" })
    Assert-Rig ($listed.Count -eq 1) "$($rig.Name): foobar2000 lists the component ($($listed -join ''))"
    return $rig
}

function Measure-Restart($rig) {
    $stopped = Stop-Rig $rig
    $started = Start-Rig $rig
    return [pscustomobject]@{ Exit = $stopped.Milliseconds; Clean = $stopped.Clean; Start = $started }
}

function Find-Alert {
    return ([RigWindows]::FindAnyWindow($alertTitle) -ne [IntPtr]::Zero)
}

function Test-Host([string]$build, [int]$port) {
    Write-Rig "---- $State on $build"
    $bare = New-Role $build 'bare' $false
    $main = New-Role $build 'main' $true
    $follower = New-Role $build 'follower' $true
    $all = @($bare, $main, $follower)
    try {
        $control = Measure-Restart $bare
        $mainTimes = Measure-Restart $main
        Note "${build}: restart without the component: exit $($control.Exit) ms, start $($control.Start) ms; with it (role off): exit $($mainTimes.Exit) ms, start $($mainTimes.Start) ms"
        Assert-Rig ($mainTimes.Clean -and $mainTimes.Start -ge 0 -and $mainTimes.Start -lt ($control.Start + 1500) -and $mainTimes.Exit -lt ($control.Exit + 1500)) "${build}: exit and start with the component are as without it"

        [void](Add-Playlist $main 'Shared' (Tracks 'Firewall' (1..2)))

        Assert-Rig (Open-UnisonPage $main) 'the main page opens'
        $applyAt = [Diagnostics.Stopwatch]::StartNew()
        Assert-Rig ((Set-PageChoice $main $idRole $roleLeader) -and (Set-PageText $main $idPort "$port") -and (Push-RigApply $main)) 'role Leader applied'
        $listening = Wait-RigUntil { (Get-Status $main) -like ($say.Listening -f $port) } 20
        Add-KnownLeader $port
        Assert-Rig $listening "the leader listens $([math]::Round($applyAt.Elapsed.TotalSeconds, 1)) s after Apply: '$(Get-Status $main)'"
        $alert = Wait-RigUntil { Find-Alert } 5
        Note "${build}: the Windows firewall prompt $(if ($alert) { 'appeared' } else { 'did not appear within 5 s' }) after the leader started listening$(if ($State -ne 'on-prompt') { " (either is allowed in state $State)" })"
        if ($alert) {
            Save-RigScreenshot (Join-Path $Out "$build-alert.png")
            foreach ($line in [RigWindows]::DescribeAny($alertTitle)) { Write-Rig "    $line" }
        }
        if ($State -eq 'on-prompt') { Assert-Rig $alert 'with the firewall on and its notices on, Windows asks about foobar2000' }
        Assert-Rig ((Get-OddDialogs $main).Count -eq 0) "no error box in the leader's foobar2000 ($((Get-OddDialogs $main) -join ', '))"
        Assert-Rig (Close-UnisonPage $main) "$($main.Name): the page closes"

        Assert-Rig (Open-UnisonPage $follower) 'the follower page opens'
        Assert-Rig ((Set-PageChoice $follower $idRole $roleFollower)) 'role Follower chosen'
        $searched = Wait-RigUntil { (Get-PageChoices $follower $idMain).Count -ge 2 } 6
        Note "${build}: the page's search found $([math]::Max(0, (Get-PageChoices $follower $idMain).Count - 1)) leader(s)$(if (-not $searched) { ' within 6 s, which is allowed here: the firewall state decides it and the follower is given the address next' }): '$(Get-Status $follower)'"
        Assert-Rig ((Enter-Address $follower "127.0.0.1:$port") -and (Push-RigApply $follower)) 'the follower is pointed at the leader on this machine'
        $connected = Wait-RigUntil { (Get-Status $follower) -like ($say.Mirrored -f 2) } 30
        Assert-Rig $connected "the follower is connected and mirrors both playlists: '$(Get-Status $follower)'"
        Assert-Follows $follower "127.0.0.1:$port"
        Assert-Rig ((Get-OddDialogs $follower).Count -eq 0) "no error box in the follower's foobar2000 ($((Get-OddDialogs $follower) -join ', '))"
        Start-Sleep -Seconds 2
        $prompts = @([RigWindows]::DescribeAll($alertTitle))
        foreach ($line in $prompts) { Write-Rig "    prompt: $line" }
        $aboutFollower = @($prompts | Where-Object { $_.IndexOf($follower.Dir, [StringComparison]::OrdinalIgnoreCase) -ge 0 })
        Assert-Rig ($aboutFollower.Count -eq 0) "Windows does not ask about the follower's foobar2000 ($($prompts.Count) prompt(s) open, $($aboutFollower.Count) about the follower)"
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"

        if ($State -eq 'on-prompt' -and (Find-Alert)) {
            $watch = [Diagnostics.Stopwatch]::StartNew()
            Assert-Rig (Open-UnisonPage $main) 'with the prompt still unanswered, the main page opens'
            Assert-Rig ((Get-Status $main) -like ($say.Listening -f $port)) "and shows the leader listening: '$(Get-Status $main)'"
            Assert-Rig (Close-UnisonPage $main) "$($main.Name): the page closes"
            Note "${build}: opening and closing the page with the prompt unanswered took $([math]::Round($watch.Elapsed.TotalSeconds, 1)) s"
            $refused = $true
            foreach ($attempt in 1..4) {
                if (-not (Find-Alert)) { break }
                $refused = (([RigWindows]::ClickAnyButton($alertTitle, 'Cancel')) -or ([RigWindows]::CloseAnyWindow($alertTitle))) -and $refused
                Start-Sleep -Seconds 1
            }
            Assert-Rig ($refused -and (Wait-RigUntil { -not (Find-Alert) } 10)) 'every prompt was refused (Cancel)'
            Assert-Rig (Open-UnisonPage $main) 'after the refusal the main page opens'
            Assert-Rig ((Set-PageChoice $main $idRole $roleOff) -and (Push-RigApply $main)) 'role Off applied'
            Assert-Rig ((Set-PageChoice $main $idRole $roleLeader) -and (Push-RigApply $main)) 'role Leader applied again'
            Assert-Rig (Wait-RigUntil { (Get-Status $main) -like ($say.Listening -f $port) } 20) "after the refusal the leader listens again: '$(Get-Status $main)'"
            Assert-Rig (Close-UnisonPage $main) "$($main.Name): the page closes"
            $again = Wait-RigUntil { Find-Alert } 4
            Note "${build}: after the refusal and a new start of listening, Windows $(if ($again) { 'asked again' } else { 'did not ask again within 4 s' }) (either is allowed: Windows decides whether to ask twice)"
            if ($again) { [void][RigWindows]::CloseAnyWindow($alertTitle) }
        }

        [void](Add-Playlist $main 'Later' @('file://D:\Music\Firewall\later.flac'))
        Assert-Rig (Open-UnisonPage $follower) 'the follower page opens again'
        Assert-Rig (Wait-RigUntil { (Get-Status $follower) -like ($say.Mirrored -f 3) } 40) "a playlist added afterwards arrives: '$(Get-Status $follower)'"
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"

        Close-Rigs @($follower, $main, $bare) -Within ($control.Exit + 1500)
        if (Find-Alert) { [void][RigWindows]::CloseAnyWindow($alertTitle) }
    } finally {
        foreach ($rig in $all) { Stop-RigHard $rig }
        if (Find-Alert) { [void][RigWindows]::CloseAnyWindow($alertTitle) }
    }
}

try {
    $port = 48011
    foreach ($build in '1.6.20', '2.26.3-x64', '2.26.3-x86') {
        if ($Only -and $build -notlike "*$Only*") { continue }
        try {
            Test-Host $build $port
        } catch {
            Assert-Rig $false "$build stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
            Save-RigScreenshot (Join-Path $Out "fw-$State-$build-stopped.png")
            Stop-Leftovers
        }
        $port += 10
    }
} catch {
    Assert-Rig $false "scenario stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
} finally {
    Complete-RigRun $Out
}

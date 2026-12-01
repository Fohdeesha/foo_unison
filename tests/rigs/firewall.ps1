#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [Parameter(Mandatory = $true)][string]$State,
    [string]$Only = ''
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$idRole = 1101
$idPort = 1103
$idStatus = 1106
$idMain = 1109
$idSearch = 1110
$idAddress = 1112
$alertTitle = 'Windows Security Alert'
$cache = Join-Path $root 'cache'
$bin = Join-Path $root 'build\bin'
$package = Join-Path $root 'build\package\foo_unison.fb2k-component'

function Note($text) { Write-Rig "note: $text" }

function Wait-Until {
    param([scriptblock]$Condition, [double]$TimeoutSeconds = 15)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while ($watch.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        if (& $Condition) { return $true }
        Start-Sleep -Milliseconds 100
    }
    return $false
}

function Get-OddDialogs($rig) {
    return ,@((Get-RigDialogTitles $rig) | Where-Object { $_ -notlike 'Preferences*' })
}

function Install-Package($rig) {
    $firstId = $rig.Process.Id
    $watch = [Diagnostics.Stopwatch]::StartNew()
    Start-Process $rig.Exe -ArgumentList '/addcomponent', "`"$package`"" -WorkingDirectory $rig.Dir
    Assert-Rig (Wait-Until { (Get-RigDialogTitles $rig) -contains 'foobar2000 Component Installer' }) "$($rig.Name): foobar2000 asks whether to install the package"
    Assert-Rig (Invoke-RigButton $rig 'foobar2000 Component Installer' 'Yes') "$($rig.Name): answered Yes"
    Assert-Rig (Wait-Until { Invoke-RigButton $rig 'Preferences: Components' 'Apply' }) "$($rig.Name): Apply pressed on the Components page"
    Start-Sleep -Milliseconds 300
    $prompted = Wait-Until { @((Get-RigDialogTitles $rig) | Where-Object { $_ -ne 'Preferences: Components' }).Count -gt 0 } 10
    if ($prompted) {
        $title = @((Get-RigDialogTitles $rig) | Where-Object { $_ -ne 'Preferences: Components' })[0]
        Assert-Rig ((Invoke-RigButton $rig $title 'OK') -or (Invoke-RigButton $rig $title 'Yes')) "$($rig.Name): restart prompt '$title' confirmed"
    } else {
        Note "$($rig.Name): no prompt followed Apply within 10 s (allowed: foobar2000 may restart without asking; the restart is checked next)"
    }
    $ready = Join-Path $rig.Driver 'ready'
    $restarted = Wait-Until {
        if (-not (Test-Path $ready)) { return $false }
        $text = ''
        try { $text = [IO.File]::ReadAllText($ready).Trim() } catch { return $false }
        return ($text -ne '' -and $text -ne "$firstId")
    } 40
    Assert-Rig $restarted "$($rig.Name): the package installed and foobar2000 restarted by itself ($([math]::Round($watch.Elapsed.TotalSeconds, 1)) s)"
    if (-not $restarted) { throw "$($rig.Name) did not come back after installing" }
    $rig.Process = Get-Process -Id ([int][IO.File]::ReadAllText($ready).Trim())
    $null = $rig.Process.Handle
    Start-Sleep -Seconds 1
    $listed = @((Invoke-Driver $rig 'components') | Where-Object { $_ -like "foo_unison`t*" })
    Assert-Rig ($listed.Count -eq 1) "$($rig.Name): foobar2000 lists the component ($($listed -join ''))"
}

function New-Instance($definition, [string]$role, [bool]$component) {
    $rig = New-Rig -Root (Join-Path $root 'rigs') -Name "fw-$State-$($definition.name)-$role" -Installer (Join-Path $cache $definition.installer) -Platform $definition.platform
    Add-RigComponent $rig (Join-Path $bin "$($definition.platform)\foo_unison_testdriver.dll")
    $started = Start-Rig $rig
    Assert-Rig ($started -ge 0) "$($rig.Name) started ($started ms)"
    Assert-Rig (Close-RigFirstRunDialog $rig) "$($rig.Name): closed the first-run appearance dialog"
    if ($component) { Install-Package $rig }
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

function Test-Host($definition, [int]$port) {
    Write-Rig "---- $State on $($definition.name)"
    $bare = New-Instance $definition 'bare' $false
    $main = New-Instance $definition 'main' $true
    $follower = New-Instance $definition 'follower' $true
    $all = @($bare, $main, $follower)
    try {
        $control = Measure-Restart $bare
        $mainTimes = Measure-Restart $main
        Note "$($definition.name): restart without the component: exit $($control.Exit) ms, start $($control.Start) ms; with it (role off): exit $($mainTimes.Exit) ms, start $($mainTimes.Start) ms"
        Assert-Rig ($mainTimes.Clean -and $mainTimes.Start -ge 0 -and $mainTimes.Start -lt ($control.Start + 1500) -and $mainTimes.Exit -lt ($control.Exit + 1500)) "$($definition.name): exit and start with the component are as without it"

        $index = (Invoke-Driver $main 'create' @('Shared'))[0]
        [void](Invoke-Driver $main 'additems' @($index, 'end', "0`tfile://D:\Music\Firewall\1.flac", "0`tfile://D:\Music\Firewall\2.flac"))

        Assert-Rig (Open-UnisonPage $main) 'the main page opens'
        $applyAt = [Diagnostics.Stopwatch]::StartNew()
        Assert-Rig ((Set-PageChoice $main $idRole 1) -and (Set-PageText $main $idPort "$port") -and (Push-RigApply $main)) 'role Leader applied'
        $listening = Wait-Until { (Get-PageText $main $idStatus) -like "Listening on port $port.*" } 20
        Assert-Rig $listening "the leader listens $([math]::Round($applyAt.Elapsed.TotalSeconds, 1)) s after Apply: '$(Get-PageText $main $idStatus)'"
        $alert = Wait-Until { Find-Alert } 5
        Note "$($definition.name): the Windows firewall prompt $(if ($alert) { 'appeared' } else { 'did not appear within 5 s' }) after the leader started listening$(if ($State -ne 'on-prompt') { " (either is allowed in state $State)" })"
        if ($alert) {
            Save-RigScreenshot (Join-Path $Out "$($definition.name)-alert.png")
            foreach ($line in [RigWindows]::DescribeAny($alertTitle)) { Write-Rig "    $line" }
        }
        if ($State -eq 'on-prompt') { Assert-Rig $alert 'with the firewall on and its notices on, Windows asks about foobar2000' }
        Assert-Rig ((Get-OddDialogs $main).Count -eq 0) "no error box in the leader's foobar2000 ($((Get-OddDialogs $main) -join ', '))"
        Assert-Rig (Close-UnisonPage $main) "$($main.Name): the page closes"

        Assert-Rig (Open-UnisonPage $follower) 'the follower page opens'
        Assert-Rig ((Set-PageChoice $follower $idRole 2)) 'role Follower chosen'
        $searched = Wait-Until { (Get-PageChoiceCount $follower $idMain) -ge 2 } 6
        Note "$($definition.name): the page's search found $([math]::Max(0, (Get-PageChoiceCount $follower $idMain) - 1)) leader(s)$(if (-not $searched) { ' within 6 s, which is allowed here: the firewall state decides it and the follower is given the address next' }): '$(Get-PageText $follower $idStatus)'"
        Assert-Rig ((Set-PageChoice $follower $idMain 0) -and (Set-PageText $follower $idAddress "127.0.0.1:$port") -and (Push-RigApply $follower)) 'the follower is pointed at the leader on this machine'
        $connected = Wait-Until { (Get-PageText $follower $idStatus) -like 'Connected to *Playlists mirrored: 2.*' } 30
        Assert-Rig $connected "the follower is connected and mirrors both playlists: '$(Get-PageText $follower $idStatus)'"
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
            Assert-Rig ((Get-PageText $main $idStatus) -like "Listening on port $port.*") "and shows the leader listening: '$(Get-PageText $main $idStatus)'"
            Assert-Rig (Close-UnisonPage $main) "$($main.Name): the page closes"
            Note "$($definition.name): opening and closing the page with the prompt unanswered took $([math]::Round($watch.Elapsed.TotalSeconds, 1)) s"
            $refused = $true
            foreach ($attempt in 1..4) {
                if (-not (Find-Alert)) { break }
                $refused = (([RigWindows]::ClickAnyButton($alertTitle, 'Cancel')) -or ([RigWindows]::CloseAnyWindow($alertTitle))) -and $refused
                Start-Sleep -Seconds 1
            }
            Assert-Rig ($refused -and (Wait-Until { -not (Find-Alert) } 10)) 'every prompt was refused (Cancel)'
            Assert-Rig (Open-UnisonPage $main) 'after the refusal the main page opens'
            Assert-Rig ((Set-PageChoice $main $idRole 0) -and (Push-RigApply $main)) 'role Off applied'
            Assert-Rig ((Set-PageChoice $main $idRole 1) -and (Push-RigApply $main)) 'role Leader applied again'
            Assert-Rig (Wait-Until { (Get-PageText $main $idStatus) -like "Listening on port $port.*" } 20) "after the refusal the leader listens again: '$(Get-PageText $main $idStatus)'"
            Assert-Rig (Close-UnisonPage $main) "$($main.Name): the page closes"
            $again = Wait-Until { Find-Alert } 4
            Note "$($definition.name): after the refusal and a new start of listening, Windows $(if ($again) { 'asked again' } else { 'did not ask again within 4 s' }) (either is allowed: Windows decides whether to ask twice)"
            if ($again) { [void][RigWindows]::CloseAnyWindow($alertTitle) }
        }

        $index = (Invoke-Driver $main 'create' @('Later'))[0]
        [void](Invoke-Driver $main 'additems' @($index, 'end', "0`tfile://D:\Music\Firewall\later.flac"))
        Assert-Rig (Open-UnisonPage $follower) 'the follower page opens again'
        Assert-Rig (Wait-Until { (Get-PageText $follower $idStatus) -like 'Connected to *Playlists mirrored: 3.*' } 40) "a playlist added afterwards arrives: '$(Get-PageText $follower $idStatus)'"
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"

        foreach ($rig in @($follower, $main, $bare)) {
            $stopped = Stop-Rig $rig
            Assert-Rig ($stopped.Clean -and $stopped.Milliseconds -lt ($control.Exit + 1500)) "$($rig.Name) closes cleanly ($($stopped.Milliseconds) ms against $($control.Exit) ms without the component, exit code $($stopped.ExitCode))"
            Assert-Rig ((Get-RigCrashReports $rig).Count -eq 0) "$($rig.Name): no crash report"
        }
        if (Find-Alert) { [void][RigWindows]::CloseAnyWindow($alertTitle) }
    } finally {
        foreach ($rig in $all) { Stop-RigHard $rig }
        if (Find-Alert) { [void][RigWindows]::CloseAnyWindow($alertTitle) }
    }
}

try {
    $definitions = @(
        @{ name = '1.6.20'; installer = 'foobar2000_v1.6.20.exe'; platform = 'Win32' },
        @{ name = '2.26.3-x64'; installer = 'foobar2000-x64_v2.26.3.exe'; platform = 'x64' },
        @{ name = '2.26.3-x86'; installer = 'foobar2000_v2.26.3.exe'; platform = 'Win32' }
    )
    $port = 48011
    foreach ($definition in $definitions) {
        if ($Only -and $definition.name -notlike "*$Only*") { continue }
        try {
            Test-Host $definition $port
        } catch {
            Assert-Rig $false "$($definition.name) stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
            Save-RigScreenshot (Join-Path $Out "fw-$State-$($definition.name)-stopped.png")
            Get-Process foobar2000 -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith((Join-Path $root 'rigs')) } | Stop-Process -Force
        }
        $port += 10
    }
} catch {
    Assert-Rig $false "scenario stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
} finally {
    Complete-RigRun $Out
}

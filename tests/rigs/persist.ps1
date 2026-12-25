#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$probe = 'D1F5A3C2-4B6E-4F70-9A1B-2C3D4E5F6071'
$port = 48151

function Get-Prop($rig, [string]$name, [string]$guid) {
    if (-not (Test-List $rig $name)) { return 'no playlist' }
    return ((Invoke-Driver $rig 'getprop' @("$(Find-Index $rig $name)", $guid))[0] -replace "`t", ' ')
}

function Add-Numbered($rig, $index, [int]$count, [string]$folder) {
    [void](Add-Paths $rig $index @(0..($count - 1) | ForEach-Object { "file://D:\Music\Persist\$folder\{0:D5}.flac" -f $_ }))
}

function Assert-Restarted($rig) {
    Assert-Rig ((Restart-Killed $rig 300) -ge 0) "$($rig.Name) started after the kill"
}

function Test-Plain([string]$label) {
    Write-Rig "---- $label, foobar2000 alone with the test driver"
    $rig = New-Instance "persist-plain-$label" $label -Plain
    try {
        $a = (Invoke-Driver $rig 'create' @('A'))[0]
        [void](Invoke-Driver $rig 'setprop' @("$a", $probe, '01'))
        Add-Numbered $rig $a 2500 'A'
        [void](Invoke-Driver $rig 'setprop' @("$a", $probe, '02'))

        $b = (Invoke-Driver $rig 'create' @('B'))[0]
        Add-Numbered $rig $b 10 'B'
        Start-Sleep -Seconds 4
        [void](Invoke-Driver $rig 'setprop' @("$b", $probe, '03'))

        $c = (Invoke-Driver $rig 'create' @('C'))[0]
        Add-Numbered $rig $c 10 'C'
        Start-Sleep -Seconds 4
        [void](Invoke-Driver $rig 'setprop' @("$c", $probe, '04'))
        Add-Numbered $rig $c 10 'C2'
        [void](Invoke-Driver $rig 'setprop' @("$c", $probe, '05'))

        $d = (Invoke-Driver $rig 'create' @('D'))[0]
        Add-Numbered $rig $d 10 'D'
        Start-Sleep -Seconds 4
        foreach ($value in '06', '07', '08') { [void](Invoke-Driver $rig 'setprop' @("$d", $probe, $value)) }

        Start-Sleep -Seconds 10
        Assert-Restarted $rig
        Note "${label}: A (create, prop 01, 2500 tracks, prop 02; kill 10 s later): $(Get-Prop $rig 'A' $probe), $(Get-Count $rig 'A') tracks"
        Note "${label}: B (10 tracks, 4 s, prop 03): $(Get-Prop $rig 'B' $probe), $(Get-Count $rig 'B') tracks"
        Note "${label}: C (10 tracks, 4 s, prop 04, 10 more tracks, prop 05): $(Get-Prop $rig 'C' $probe), $(Get-Count $rig 'C') tracks"
        Note "${label}: D (10 tracks, 4 s, props 06 07 08 at once): $(Get-Prop $rig 'D' $probe), $(Get-Count $rig 'D') tracks"

        foreach ($wait in 2, 30, 70) {
            $index = Find-Index $rig 'B'
            $value = '{0:X2}' -f (16 + $wait)
            [void](Invoke-Driver $rig 'setprop' @("$index", $probe, $value))
            Start-Sleep -Seconds $wait
            Assert-Restarted $rig
            Note "${label}: B, prop $value written alone, killed $wait s later: $(Get-Prop $rig 'B' $probe)"
            $index = Find-Index $rig 'C'
            $value = '{0:X2}' -f (128 + $wait)
            Add-Numbered $rig $index 5 "C$wait"
            [void](Invoke-Driver $rig 'setprop' @("$index", $probe, $value))
            Start-Sleep -Seconds $wait
            Assert-Restarted $rig
            Note "${label}: C, 5 tracks added then prop $value, killed $wait s later: $(Get-Prop $rig 'C' $probe), $(Get-Count $rig 'C') tracks"
        }
    } finally {
        Stop-RigHard $rig
    }
}

function Get-Tags($rig) {
    $tags = @{}
    $current = $null
    foreach ($line in (Invoke-Driver $rig 'dump' @($mirrorProperty) 120)) {
        $parts = $line -split "`t"
        if ($parts[0] -eq 'P') { $current = "$($parts[2]) ($($parts[3]) tracks)"; $tags[$current] = 'no tag' }
        elseif ($parts[0] -eq 'X' -and $current) { $tags[$current] = $parts[2] }
    }
    return $tags
}

function Test-Follower([string]$label, $leader) {
    Write-Rig "---- $label follower: which tag writes survive a kill"
    $rig = New-Instance "persist-follower-$label" $label
    try {
        Set-Follower $rig $port -Quick
        Assert-Rig (Wait-RigUntil { (Get-Count $rig 'Big') -eq (Get-Count $leader 'Big') -and (Get-Count $rig 'Small') -eq (Get-Count $leader 'Small') } 60) "$($rig.Name) mirrors Big and Small with the leader's track counts"
        foreach ($wait in 20, 75) {
            Start-Sleep -Seconds $wait
            $before = Get-Tags $rig
            Stop-RigHard $rig
            Remove-RigComponent $rig 'foo_unison.dll'
            Assert-Rig ((Start-Rig $rig) -ge 0) "$($rig.Name) started without the component after the kill"
            $after = Get-Tags $rig
            foreach ($key in @($before.Keys | Sort-Object)) {
                $then = $before[$key]
                $now = if ($after.ContainsKey($key)) { $after[$key] } else { 'playlist gone or changed size' }
                Note "${label}, killed $wait s after the sync: $key tag $(if ($then -eq $now) { 'kept' } else { "was $then, is now $now" })"
            }
            foreach ($key in @($after.Keys | Where-Object { -not $before.ContainsKey($_) })) { Note "${label}, killed $wait s after the sync: after the restart there is $key with tag $($after[$key])" }
            $stopped = Stop-Rig $rig
            Assert-Rig $stopped.Clean "$($rig.Name) closed cleanly without the component"
            Add-Unison $rig
            Assert-Rig ((Start-Rig $rig) -ge 0) "$($rig.Name) started again with the component"
            Assert-Rig (Wait-RigUntil { (Get-Count $rig 'Big') -eq (Get-Count $leader 'Big') } 60) "$($rig.Name), started again with the component $wait s after the sync, mirrors Big with the leader's track count"
            Start-Sleep -Seconds 5
            $copies = Get-LocalCopies $rig
            Note "${label}, killed $wait s after the sync: copies made once the component ran again: $(if ($copies.Count) { $copies -join ', ' } else { 'none' })"
            foreach ($line in (Get-ConsoleLines $rig -Clear)) { Note "  console: $line" }
            [void](Invoke-Driver $leader 'reverse' @("$(Find-Index $leader 'Big')") 60)
            Add-Items $leader (Find-Index $leader 'Small') @("file://D:\Music\Persist\Small\more $wait.flac")
            Assert-Rig (Wait-RigUntil { (Get-Count $rig 'Small') -eq (Get-Count $leader 'Small') } 60) "$($rig.Name) took the leader's next change"
        }
    } finally {
        Stop-RigHard $rig
    }
}

try {
    Test-Plain '2.26.3-x64'
    Test-Plain '2.26.3-x86'

    $leader = New-Instance 'persist-leader' '2.26.3-x64'
    Add-Numbered $leader (Add-Playlist $leader 'Big') 2500 'Big'
    Add-Numbered $leader (Add-Playlist $leader 'Small') 30 'Small'
    Set-Leader $leader $port

    Test-Follower '2.26.3-x64' $leader
    Test-Follower '2.26.3-x86' $leader
} catch {
    Assert-Rig $false "persist stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'persist-stopped.png')
} finally {
    Complete-RigRun $Out
}

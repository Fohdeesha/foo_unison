#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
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
$idAddress = 1112
$mirrorProperty = '9B526E5C-C5B7-4FE6-B2E7-C4DDFC882998'
$probe = 'D1F5A3C2-4B6E-4F70-9A1B-2C3D4E5F6071'
$cache = Join-Path $root 'cache'
$bin = Join-Path $root 'build\bin'
$port = 48151

function Note($text) { Write-Rig "note: $text" }

function Wait-Until {
    param([scriptblock]$Condition, [double]$TimeoutSeconds = 15)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while ($watch.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        if (& $Condition) { return $true }
        Start-Sleep -Milliseconds 200
    }
    return $false
}

function New-Instance([string]$name, [string]$installer, [string]$platform, [bool]$withComponent) {
    $rig = New-Rig -Root (Join-Path $root 'rigs') -Name $name -Installer (Join-Path $cache $installer) -Platform $platform
    Add-RigComponent $rig (Join-Path $bin "$platform\foo_unison_testdriver.dll")
    if ($withComponent) { Add-RigComponent $rig (Join-Path $bin "$platform\foo_unison.dll") }
    Assert-Rig ((Start-Rig $rig) -ge 0) "$name started"
    Assert-Rig (Close-RigFirstRunDialog $rig) "${name}: closed the first-run appearance dialog"
    return $rig
}

function Find-Index($rig, [string]$name) {
    foreach ($line in (Invoke-Driver $rig 'list' @() 30)) {
        $parts = $line -split "`t"
        if ($parts[0] -eq 'P' -and $parts[2] -ceq $name) { return [int]$parts[1] }
    }
    return -1
}

function Get-Count($rig, [string]$name) {
    foreach ($line in (Invoke-Driver $rig 'list' @() 30)) {
        $parts = $line -split "`t"
        if ($parts[0] -eq 'P' -and $parts[2] -ceq $name) { return [int]$parts[3] }
    }
    return -1
}

function Get-Prop($rig, [string]$name, [string]$guid) {
    $index = Find-Index $rig $name
    if ($index -lt 0) { return 'no playlist' }
    return ((Invoke-Driver $rig 'getprop' @("$index", $guid))[0] -replace "`t", ' ')
}

function Add-File($rig, [int]$index, [int]$count, [string]$folder) {
    $file = Join-Path $Out "$($rig.Name)-items.txt"
    $lines = for ($i = 0; $i -lt $count; $i++) { "0`tfile://D:\Music\Persist\$folder\{0:D5}.flac" -f $i }
    [IO.File]::WriteAllLines($file, [string[]]$lines, (New-Object Text.UTF8Encoding $false))
    [void](Invoke-Driver $rig 'additemsfile' @("$index", 'end', $file) 120)
}

function Restart-Killed($rig) {
    Stop-RigHard $rig
    Start-Sleep -Milliseconds 300
    Assert-Rig ((Start-Rig $rig) -ge 0) "$($rig.Name) started after the kill"
}

function Test-Plain([string]$label, [string]$installer, [string]$platform) {
    Write-Rig "---- $label, foobar2000 alone with the test driver"
    $rig = New-Instance "persist-plain-$label" $installer $platform $false
    try {
        $a = (Invoke-Driver $rig 'create' @('A'))[0]
        [void](Invoke-Driver $rig 'setprop' @("$a", $probe, '01'))
        Add-File $rig $a 2500 'A'
        [void](Invoke-Driver $rig 'setprop' @("$a", $probe, '02'))

        $b = (Invoke-Driver $rig 'create' @('B'))[0]
        Add-File $rig $b 10 'B'
        Start-Sleep -Seconds 4
        [void](Invoke-Driver $rig 'setprop' @("$b", $probe, '03'))

        $c = (Invoke-Driver $rig 'create' @('C'))[0]
        Add-File $rig $c 10 'C'
        Start-Sleep -Seconds 4
        [void](Invoke-Driver $rig 'setprop' @("$c", $probe, '04'))
        Add-File $rig $c 10 'C2'
        [void](Invoke-Driver $rig 'setprop' @("$c", $probe, '05'))

        $d = (Invoke-Driver $rig 'create' @('D'))[0]
        Add-File $rig $d 10 'D'
        Start-Sleep -Seconds 4
        foreach ($value in '06', '07', '08') { [void](Invoke-Driver $rig 'setprop' @("$d", $probe, $value)) }

        Start-Sleep -Seconds 10
        Restart-Killed $rig
        Note "${label}: A (create, prop 01, 2500 tracks, prop 02; kill 10 s later): $(Get-Prop $rig 'A' $probe), $(Get-Count $rig 'A') tracks"
        Note "${label}: B (10 tracks, 4 s, prop 03): $(Get-Prop $rig 'B' $probe), $(Get-Count $rig 'B') tracks"
        Note "${label}: C (10 tracks, 4 s, prop 04, 10 more tracks, prop 05): $(Get-Prop $rig 'C' $probe), $(Get-Count $rig 'C') tracks"
        Note "${label}: D (10 tracks, 4 s, props 06 07 08 at once): $(Get-Prop $rig 'D' $probe), $(Get-Count $rig 'D') tracks"

        foreach ($wait in 2, 30, 70) {
            $index = Find-Index $rig 'B'
            $value = '{0:X2}' -f (16 + $wait)
            [void](Invoke-Driver $rig 'setprop' @("$index", $probe, $value))
            Start-Sleep -Seconds $wait
            Restart-Killed $rig
            Note "${label}: B, prop $value written alone, killed $wait s later: $(Get-Prop $rig 'B' $probe)"
            $index = Find-Index $rig 'C'
            $value = '{0:X2}' -f (128 + $wait)
            Add-File $rig $index 5 "C$wait"
            [void](Invoke-Driver $rig 'setprop' @("$index", $probe, $value))
            Start-Sleep -Seconds $wait
            Restart-Killed $rig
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

function Test-Follower([string]$label, [string]$installer, [string]$platform, $leader) {
    Write-Rig "---- $label follower: which tag writes survive a kill"
    $rig = New-Instance "persist-follower-$label" $installer $platform $true
    try {
        Assert-Rig (Open-UnisonPage $rig) "$($rig.Name): the page opens"
        $done = (Set-PageChoice $rig $idRole 2) -and (Set-PageChoice $rig $idMain 0) -and (Set-PageText $rig $idAddress "127.0.0.1:$port")
        Assert-Rig ($done -and (Push-RigApply $rig)) "$($rig.Name): Follower applied"
        Assert-Rig (Wait-Until { (Get-PageText $rig $idStatus) -like 'Connected to *' } 30) "$($rig.Name) follows: '$(Get-PageText $rig $idStatus)'"
        Assert-Rig (Close-UnisonPage $rig) "$($rig.Name): the page closes"
        Assert-Rig (Wait-Until { (Get-Count $rig 'Big') -eq (Get-Count $leader 'Big') -and (Get-Count $rig 'Small') -eq (Get-Count $leader 'Small') } 60) "$($rig.Name) mirrors Big and Small with the leader's track counts"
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
            Add-RigComponent $rig (Join-Path $bin "$platform\foo_unison.dll")
            Assert-Rig ((Start-Rig $rig) -ge 0) "$($rig.Name) started again with the component"
            Assert-Rig (Wait-Until { (Get-Count $rig 'Big') -eq (Get-Count $leader 'Big') } 60) "$($rig.Name), started again with the component $wait s after the sync, mirrors Big with the leader's track count"
            Start-Sleep -Seconds 5
            $copies = @((Invoke-Driver $rig 'list' @() 30) | ForEach-Object { ($_ -split "`t")[2] } | Where-Object { $_ -like '*(local*' })
            Note "${label}, killed $wait s after the sync: copies made once the component ran again: $(if ($copies.Count) { $copies -join ', ' } else { 'none' })"
            foreach ($line in (Invoke-Driver $rig 'console' @('clear') 20)) { if ($line -like '*Unison*') { Note "  console: $line" } }
            [void](Invoke-Driver $leader 'reverse' @("$(Find-Index $leader 'Big')") 60)
            [void](Invoke-Driver $leader 'additems' @("$(Find-Index $leader 'Small')", 'end', "0`tfile://D:\Music\Persist\Small\more $wait.flac"))
            Assert-Rig (Wait-Until { (Get-Count $rig 'Small') -eq (Get-Count $leader 'Small') } 60) "$($rig.Name) took the leader's next change"
        }
    } finally {
        Stop-RigHard $rig
    }
}

$leader = $null
try {
    Test-Plain '2.26.3-x64' 'foobar2000-x64_v2.26.3.exe' 'x64'
    Test-Plain '2.26.3-x86' 'foobar2000_v2.26.3.exe' 'Win32'

    $leader = New-Instance 'persist-leader' 'foobar2000-x64_v2.26.3.exe' 'x64' $true
    $big = (Invoke-Driver $leader 'create' @('Big'))[0]
    Add-File $leader $big 2500 'Big'
    $small = (Invoke-Driver $leader 'create' @('Small'))[0]
    Add-File $leader $small 30 'Small'
    Assert-Rig (Open-UnisonPage $leader) 'leader: the page opens'
    Assert-Rig ((Set-PageChoice $leader $idRole 1) -and (Set-PageText $leader $idPort "$port") -and (Push-RigApply $leader)) 'leader: Leader applied'
    Assert-Rig (Wait-Until { (Get-PageText $leader $idStatus) -like "Listening on port $port.*" } 20) "leader listens: '$(Get-PageText $leader $idStatus)'"
    Assert-Rig (Close-UnisonPage $leader) "$($leader.Name): the page closes"

    Test-Follower '2.26.3-x64' 'foobar2000-x64_v2.26.3.exe' 'x64' $leader
    Test-Follower '2.26.3-x86' 'foobar2000_v2.26.3.exe' 'Win32' $leader
} catch {
    Assert-Rig $false "persist stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'persist-stopped.png')
} finally {
    if ($leader) { Stop-RigHard $leader }
    Complete-RigRun $Out
}

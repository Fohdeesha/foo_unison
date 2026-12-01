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
$cache = Join-Path $root 'cache'
$bin = Join-Path $root 'build\bin'
$port = 48161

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

function New-Instance([string]$name, [string]$installer, [string]$platform) {
    $rig = New-Rig -Root (Join-Path $root 'rigs') -Name $name -Installer (Join-Path $cache $installer) -Platform $platform
    Add-RigComponent $rig (Join-Path $bin "$platform\foo_unison_testdriver.dll")
    Add-RigComponent $rig (Join-Path $bin "$platform\foo_unison.dll")
    Assert-Rig ((Start-Rig $rig) -ge 0) "$name started"
    Assert-Rig (Close-RigFirstRunDialog $rig) "${name}: closed the first-run appearance dialog"
    return $rig
}

function Get-Count($rig, [string]$name) {
    foreach ($line in (Invoke-Driver $rig 'list' @() 30)) {
        $parts = $line -split "`t"
        if ($parts[0] -eq 'P' -and $parts[2] -ceq $name) { return [int]$parts[3] }
    }
    return -1
}

function Get-Copies($rig) {
    return ,@((Invoke-Driver $rig 'list' @() 30) | ForEach-Object { ($_ -split "`t")[2] } | Where-Object { $_ -like '*(local*' })
}

function Save-Dump($rig, [string]$label) {
    $file = Join-Path $Out "$($rig.Name)-$label.txt"
    [IO.File]::WriteAllLines($file, [string[]](Invoke-Driver $rig 'dump' @($mirrorProperty) 120), (New-Object Text.UTF8Encoding $false))
}

function Show-Console($rig, [string]$label) {
    foreach ($line in (Invoke-Driver $rig 'console' @('clear') 20)) { if ($line -like '*Unison*') { Note "  $($rig.Name) $label console: $line" } }
}

function Get-Status($rig) {
    if (-not (Open-UnisonPage $rig)) { Assert-Rig $false "$($rig.Name): the page opens to read its status" }
    $text = Get-PageText $rig $idStatus
    if (-not (Close-UnisonPage $rig)) { Assert-Rig $false "$($rig.Name): the page closes after its status was read" }
    return $text
}

$all = @()
try {
    $leader = New-Instance 'restart-leader' 'foobar2000-x64_v2.26.3.exe' 'x64'
    $all += $leader
    $file = Join-Path $Out 'big.txt'
    $lines = for ($i = 0; $i -lt 2500; $i++) { "0`tfile://D:\Music\Restart\Big\{0:D5}.flac" -f $i }
    [IO.File]::WriteAllLines($file, [string[]]$lines, (New-Object Text.UTF8Encoding $false))
    $big = (Invoke-Driver $leader 'create' @('Big'))[0]
    [void](Invoke-Driver $leader 'additemsfile' @("$big", 'end', $file) 120)
    $small = (Invoke-Driver $leader 'create' @('Small'))[0]
    [void](Invoke-Driver $leader 'additems' @("$small", 'end', "0`tfile://D:\Music\Restart\Small\1.flac", "0`tfile://D:\Music\Restart\Small\2.flac", "0`tfile://D:\Music\Restart\Small\3.flac"))
    Assert-Rig (Open-UnisonPage $leader) 'leader: the page opens'
    Assert-Rig ((Set-PageChoice $leader $idRole 1) -and (Set-PageText $leader $idPort "$port") -and (Push-RigApply $leader)) 'leader: Leader applied'
    Assert-Rig (Wait-Until { (Get-PageText $leader $idStatus) -like "Listening on port $port.*" } 20) "leader listens: '$(Get-PageText $leader $idStatus)'"
    Assert-Rig (Close-UnisonPage $leader) "$($leader.Name): the page closes"

    $definitions = @(
        @{ name = 'restart-2x64'; installer = 'foobar2000-x64_v2.26.3.exe'; platform = 'x64' },
        @{ name = 'restart-2x86'; installer = 'foobar2000_v2.26.3.exe'; platform = 'Win32' },
        @{ name = 'restart-1620'; installer = 'foobar2000_v1.6.20.exe'; platform = 'Win32' }
    )
    $followers = @()
    foreach ($definition in $definitions) {
        $rig = New-Instance $definition.name $definition.installer $definition.platform
        $rig | Add-Member -NotePropertyName Plat -NotePropertyValue $definition.platform
        $all += $rig
        $followers += $rig
        Assert-Rig (Open-UnisonPage $rig) "$($rig.Name): the page opens"
        $done = (Set-PageChoice $rig $idRole 2) -and (Set-PageChoice $rig $idMain 0) -and (Set-PageText $rig $idAddress "127.0.0.1:$port")
        Assert-Rig ($done -and (Push-RigApply $rig)) "$($rig.Name): Follower applied"
        Assert-Rig (Wait-Until { (Get-PageText $rig $idStatus) -like 'Connected to *' } 30) "$($rig.Name) follows: '$(Get-PageText $rig $idStatus)'"
        Assert-Rig (Close-UnisonPage $rig) "$($rig.Name): the page closes"
    }
    foreach ($rig in $followers) { Assert-Rig (Wait-Until { (Get-Count $rig 'Big') -eq 2500 -and (Get-Count $rig 'Small') -eq 3 } 60) "$($rig.Name) mirrors Big and Small" }
    Start-Sleep -Seconds 10
    foreach ($rig in $followers) {
        Save-Dump $rig 'before-clean-restart'
        Show-Console $rig 'first sync'
    }

    Write-Rig '---- a clean close and start of each follower'
    foreach ($rig in $followers) {
        $stopped = Stop-Rig $rig
        Assert-Rig $stopped.Clean "$($rig.Name) closed cleanly"
        Assert-Rig ((Start-Rig $rig) -ge 0) "$($rig.Name) started again"
    }
    Start-Sleep -Seconds 10
    foreach ($rig in $followers) {
        Save-Dump $rig 'after-clean-restart'
        $copies = Get-Copies $rig
        Note "$($rig.Name) after a clean restart: copies $(if ($copies.Count) { $copies -join ', ' } else { 'none' }); status '$(Get-Status $rig)'"
        Show-Console $rig 'after a clean restart'
        Assert-Rig ($copies.Count -eq 0) "$($rig.Name): a clean restart makes no local copy ($($copies -join ', '))"
    }

    Write-Rig '---- 30 s of quiet, then a kill; the state is read back without the component'
    Start-Sleep -Seconds 30
    foreach ($rig in $followers) {
        Save-Dump $rig 'before-kill'
        Stop-RigHard $rig
        Remove-RigComponent $rig 'foo_unison.dll'
        Assert-Rig ((Start-Rig $rig) -ge 0) "$($rig.Name) started without the component after the kill"
        Save-Dump $rig 'after-kill-without-component'
        Stop-RigHard $rig
        Add-RigComponent $rig (Join-Path $bin "$($rig.Plat)\foo_unison.dll")
        Assert-Rig ((Start-Rig $rig) -ge 0) "$($rig.Name) started with the component after a second kill"
    }
    Start-Sleep -Seconds 10
    foreach ($rig in $followers) {
        $copies = Get-Copies $rig
        Note "$($rig.Name) after the kills: copies $(if ($copies.Count) { $copies -join ', ' } else { 'none' }); status '$(Get-Status $rig)'"
        Show-Console $rig 'after the kills'
        Save-Dump $rig 'after-kill-with-component'
    }
    foreach ($rig in $all) { [void](Stop-Rig $rig) }
} catch {
    Assert-Rig $false "restart stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'restart-stopped.png')
} finally {
    foreach ($rig in $all) { Stop-RigHard $rig }
    Complete-RigRun $Out
}

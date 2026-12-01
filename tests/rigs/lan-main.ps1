#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [int]$Followers = 2,
    [int]$WaitForFollowersSeconds = 420,
    [int]$Port = 47816,
    [switch]$Blocked
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$idRole = 1101
$idName = 1102
$idPort = 1103
$idStatus = 1106

function Note($text) { Write-Rig "note: $text" }

function Add-Playlist($rig, [string]$name, [string[]]$paths) {
    $index = (Invoke-Driver $rig 'create' @($name))[0]
    if ($paths.Count -gt 0) {
        $entries = $paths | ForEach-Object { "0`t$_" }
        [void](Invoke-Driver $rig 'additems' (@($index, 'end') + $entries))
    }
    return $index
}

function Find-Index($rig, [string]$name) {
    foreach ($line in (Invoke-Driver $rig 'list')) {
        $parts = $line -split "`t"
        if ($parts[0] -eq 'P' -and $parts[2] -ceq $name) { return [int]$parts[1] }
    }
    return -1
}

function Get-FollowerCount($rig) {
    $status = Get-PageText $rig $idStatus
    if ($status -match 'Followers connected: (\d+)') { return [int]$Matches[1] }
    return -1
}

$rig = $null
try {
    $rig = New-Rig -Root (Join-Path $root 'rigs') -Name 'lan-main-1.6.20' -Installer (Join-Path $root 'cache\foobar2000_v1.6.20.exe') -Platform 'Win32'
    Add-RigComponent $rig (Join-Path $root 'build\bin\Win32\foo_unison_testdriver.dll')
    Add-RigComponent $rig (Join-Path $root 'build\bin\Win32\foo_unison.dll')
    Assert-Rig ((Start-Rig $rig) -ge 0) 'the leader started'
    Assert-Rig (Close-RigFirstRunDialog $rig) 'closed the first-run appearance dialog'

    $bigList = Join-Path $Out 'big.txt'
    $paths = for ($i = 0; $i -lt 20000; $i++) { 'file://D:\Music\Artist {0:D3}\Album {1:D2}\{2:D2} - Track {3:D5}.flac' -f ($i % 300), ($i % 23), ($i % 17 + 1), $i }
    [IO.File]::WriteAllLines($bigList, $paths, (New-Object Text.UTF8Encoding $false))
    [void](Add-Playlist $rig 'Rock' @('file://D:\Music\Rock\01.flac', 'file://D:\Music\Rock\02.flac', 'file://D:\Music\Rock\03.flac'))
    [void](Add-Playlist $rig ("T" + [char]0x00EB + "st " + [char]0x6D4B + [char]0x8BD5) @(("file://D:\Music\" + [char]0x00FC + "ml\" + [char]0x6D4B + ".flac"), 'file://\\server\share\x.mp3'))
    [void](Add-Playlist $rig 'Empty' @())
    [void](Add-Playlist $rig 'Twin' @('file://D:\Music\Twin\a.flac'))
    [void](Add-Playlist $rig 'Twin' @('file://D:\Music\Twin\b.flac', 'file://D:\Music\Twin\c.flac'))
    [void](Add-Playlist $rig 'Selection' @('file://D:\Music\Rock\01.flac'))
    $big = (Invoke-Driver $rig 'create' @('Big'))[0]
    [void](Invoke-Driver $rig 'additemsfile' @($big, 'end', $bigList) 60)

    Assert-Rig (Open-UnisonPage $rig) 'the Unison page opens'
    $entered = (Set-PageChoice $rig $idRole 1) -and (Set-PageText $rig $idName "Main on $env:COMPUTERNAME") -and (Set-PageText $rig $idPort "$Port")
    Assert-Rig ($entered -and (Push-RigApply $rig)) 'main role applied'
    Assert-Rig (Wait-RigUntil { (Get-PageText $rig $idStatus) -like "Listening on port $Port.*" } 30) "listening: '$(Get-PageText $rig $idStatus)'"
    Note "the leader is up at $(Get-Date -Format 'HH:mm:ss'), waiting up to $WaitForFollowersSeconds s for $Followers followers"

    $alertTitle = 'Windows Security Alert'
    if ($Blocked) {
        $alert = Wait-RigUntil { [RigWindows]::FindAnyWindow($alertTitle) -ne [IntPtr]::Zero } 10
        Assert-Rig $alert 'Windows asks whether foobar2000 may accept connections (the firewall is on with its notices)'
        if ($alert) {
            Save-RigScreenshot (Join-Path $Out 'firewall-prompt.png')
            foreach ($line in [RigWindows]::DescribeAll($alertTitle)) { Write-Rig "    prompt: $line" }
        }
        $through = Wait-RigUntil { (Get-FollowerCount $rig) -gt 0 } 150
        Assert-Rig (-not $through) "with the prompt unanswered no follower from the other PC got through: '$(Get-PageText $rig $idStatus)'"
        Assert-Rig ((Get-PageText $rig $idStatus) -like "Listening on port $Port.*") "the leader still says it listens: '$(Get-PageText $rig $idStatus)'"
        foreach ($attempt in 1..4) {
            if ([RigWindows]::FindAnyWindow($alertTitle) -eq [IntPtr]::Zero) { break }
            [void](([RigWindows]::ClickAnyButton($alertTitle, 'Cancel')) -or ([RigWindows]::CloseAnyWindow($alertTitle)))
            Start-Sleep -Seconds 1
        }
        $arrived = $false
    } else {
        $arrived = Wait-RigUntil { (Get-FollowerCount $rig) -ge $Followers } $WaitForFollowersSeconds
        Assert-Rig $arrived "followers from the other PC connected: '$(Get-PageText $rig $idStatus)'"
    }
    if ($arrived) {
        Start-Sleep -Seconds 8
        foreach ($phase in 1..6) {
            $stamp = Get-Date -Format 'HH:mm:ss.fff'
            [void](Add-Playlist $rig "Phase $phase" @(1..$phase | ForEach-Object { "file://D:\Music\Phase $phase\$_.flac" }))
            [void](Invoke-Driver $rig 'additems' @("$(Find-Index $rig 'Rock')", 'end', "0`tfile://D:\Music\Rock\phase $phase.flac"))
            if ($phase -eq 3) { [void](Invoke-Driver $rig 'rename' @("$(Find-Index $rig 'Twin')", 'Twin renamed')) }
            if ($phase -eq 4) { [void](Invoke-Driver $rig 'remove' @("$(Find-Index $rig 'Empty')")) }
            if ($phase -eq 5) { [void](Invoke-Driver $rig 'reverse' @("$(Find-Index $rig 'Big')") 60) }
            Note "phase $phase edited at $stamp"
            Start-Sleep -Seconds 12
        }
        $left = Wait-RigUntil { (Get-FollowerCount $rig) -eq 0 } 300
        Assert-Rig $left "the followers finished and left: '$(Get-PageText $rig $idStatus)'"
    }
    Assert-Rig (Close-UnisonPage $rig) "$($rig.Name): the page closes"
    $stopped = Stop-Rig $rig
    Assert-Rig $stopped.Clean "the leader closes cleanly ($($stopped.Milliseconds) ms, exit code $($stopped.ExitCode))"
    Assert-Rig ((Get-RigCrashReports $rig).Count -eq 0) 'no crash report'
} catch {
    Assert-Rig $false "scenario stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
} finally {
    if ($rig) { Stop-RigHard $rig }
    Complete-RigRun $Out
}

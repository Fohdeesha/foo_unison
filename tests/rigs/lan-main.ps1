#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [int]$Followers = 2,
    [int]$WaitForFollowersSeconds = 420,
    [int]$Port = 47816,
    [switch]$Blocked,
    [string[]]$TestPcs = @('192.168.1.90', '192.168.1.93')
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out -PortName 'lan' -Peers $TestPcs

function Get-FollowerCount($rig) {
    $status = Get-Status $rig
    if ($status -match $say.FollowerCount) { return [int]$Matches[1] }
    return -1
}

$rig = $null
try {
    $rig = New-Instance 'lan-main-1.6.20' '1.6.20'
    Add-SampleSet $rig

    Set-Leader $rig $Port "Main on $env:COMPUTERNAME"
    Assert-Rig (Open-UnisonPage $rig) 'the Unison page opens'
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
        Assert-Rig (-not $through) "with the prompt unanswered no follower from the other PC got through: '$(Get-Status $rig)'"
        Assert-Rig ((Get-Status $rig) -like ($say.Listening -f $Port)) "the leader still says it listens: '$(Get-Status $rig)'"
        foreach ($attempt in 1..4) {
            if ([RigWindows]::FindAnyWindow($alertTitle) -eq [IntPtr]::Zero) { break }
            [void](([RigWindows]::ClickAnyButton($alertTitle, 'Cancel')) -or ([RigWindows]::CloseAnyWindow($alertTitle)))
            Start-Sleep -Seconds 1
        }
        $arrived = $false
    } else {
        $arrived = Wait-RigUntil { (Get-FollowerCount $rig) -ge $Followers } $WaitForFollowersSeconds
        Assert-Rig $arrived "followers from the other PC connected: '$(Get-Status $rig)'"
    }
    if ($arrived) {
        Start-Sleep -Seconds 8
        foreach ($phase in 1..6) {
            $stamp = Get-Date -Format 'HH:mm:ss.fff'
            [void](Add-Playlist $rig "Phase $phase" @(1..$phase | ForEach-Object { "file://D:\Music\Phase $phase\$_.flac" }))
            Add-Items $rig (Find-Index $rig 'Rock') @("file://D:\Music\Rock\phase $phase.flac")
            if ($phase -eq 3) { [void](Invoke-Driver $rig 'rename' @("$(Find-Index $rig 'Twin')", 'Twin renamed')) }
            if ($phase -eq 4) { [void](Invoke-Driver $rig 'remove' @("$(Find-Index $rig 'Empty')")) }
            if ($phase -eq 5) { [void](Invoke-Driver $rig 'reverse' @("$(Find-Index $rig 'Big')") 60) }
            Note "phase $phase edited at $stamp"
            Start-Sleep -Seconds 12
        }
        $left = Wait-RigUntil { (Get-FollowerCount $rig) -eq 0 } 300
        Assert-Rig $left "the followers finished and left: '$(Get-Status $rig)'"
    }
    Assert-Rig (Close-UnisonPage $rig) "$($rig.Name): the page closes"
    Close-Rigs @($rig)
} catch {
    Assert-Rig $false "scenario stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
} finally {
    Complete-RigRun $Out
}

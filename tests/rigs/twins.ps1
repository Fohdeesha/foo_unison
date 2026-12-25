#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$port = 48401
$settle = 30

function New-Copy($rig) {
    $folder = "$($rig.Dir)-copy"
    if (Test-Path $folder) { Remove-Item $folder -Recurse -Force }
    Copy-Item $rig.Dir $folder -Recurse
    Remove-Item (Join-Path $folder 'profile\unison-testdriver') -Recurse -Force -ErrorAction SilentlyContinue
    return (New-RigObject "$($rig.Name)-copy" $folder (Join-Path $folder 'profile') $rig.Platform)
}

try {
    $leader = New-Instance 'twins-leader-2.26.3-x86' '2.26.3-x86'
    $firsts = @((New-Instance 'twins-follower-1.6.20' '1.6.20'), (New-Instance 'twins-follower-2.26.3-x64' '2.26.3-x64'))
    foreach ($name in 'Rock', 'Jazz') { [void](Add-Playlist $leader $name (Tracks $name (1..4))) }
    foreach ($rig in $firsts) { [void](Add-Playlist $rig 'Mine' @(Mine 'm1')) }
    Start-Following $leader $firsts $port

    Write-Rig '---- each follower is copied whole and started beside its copy'
    foreach ($rig in $firsts) { Assert-Rig (Stop-Rig $rig).Clean "$($rig.Name) closes cleanly" }
    $copies = @($firsts | ForEach-Object { New-Copy $_ })
    foreach ($rig in $firsts) {
        Assert-Rig ((Start-Rig $rig) -ge 0) "$($rig.Name) started again"
        Wait-Follows $rig
    }
    foreach ($copy in $copies) {
        Assert-Rig ((Start-Rig $copy) -ge 0) "$($copy.Name) started beside it"
    }
    foreach ($copy in $copies) {
        $new = Wait-RigUntil { (Get-LineCount $copy $say.LogNewIdentity) -eq 1 } 120
        Assert-Rig $new "$($copy.Name): the copy says once that it takes a new identity ($(Get-LineCount $copy $say.LogNewIdentity))"
        Wait-Follows $copy
    }
    foreach ($rig in $firsts) { Assert-Rig ((Get-LineCount $rig $say.LogNewIdentity) -eq 0) "$($rig.Name): the first one keeps its identity" }
    Assert-Rig (Open-UnisonPage $leader) "$($leader.Name): the page opens"
    Assert-Rig (Wait-Status $leader ($say.Followers -f 4) 15) "$($leader.Name): four followers are connected: '$(Get-Status $leader)'"
    Assert-Rig (Close-UnisonPage $leader) "$($leader.Name): the page closes"

    $before = Get-LineCount $leader '*connected from*'
    $kept = @{}
    foreach ($rig in $firsts) { $kept[$rig.Name] = Get-LineCount $rig $say.LogConnected }
    Start-Sleep -Seconds $settle
    $after = Get-LineCount $leader '*connected from*'
    Assert-Rig ($after -eq $before) "$($leader.Name): nobody connects anew in $settle s, so they do not throw each other out ($($after - $before))"
    foreach ($rig in $firsts) { Assert-Rig ((Get-LineCount $rig $say.LogConnected) -eq $kept[$rig.Name]) "$($rig.Name): it kept its connection" }
    Add-Items $leader (Find-Index $leader 'Rock') (Tracks 'Rock' 5)
    foreach ($rig in $firsts + $copies) { Assert-Mirrors $leader $rig 'it follows, with the leader''s latest change' }
    Close-Rigs (@($leader) + $firsts + $copies)
} catch {
    Assert-Rig $false "twins stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'twins-stopped.png')
} finally {
    Complete-RigRun $Out
}

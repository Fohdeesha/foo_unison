#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$port = 48161
$tabbed = 'Tab in the paths'

function Save-Dump($rig, [string]$label) {
    $file = Join-Path $Out "$($rig.Name)-$label.txt"
    [IO.File]::WriteAllLines($file, [string[]](Invoke-Driver $rig 'dump' @($mirrorProperty) 120), (New-Object Text.UTF8Encoding $false))
}

function Show-Console($rig, [string]$label) {
    foreach ($line in (Get-ConsoleLines $rig -Clear)) { Note "  $($rig.Name) $label console: $line" }
}

function Assert-Whole($rig, [string]$when) {
    $copies = Get-LocalCopies $rig
    Note "$($rig.Name) ${when}: copies $(if ($copies.Count) { $copies -join ', ' } else { 'none' }); status '$(Read-Status $rig)'"
    Show-Console $rig $when
    $ordinary = @($copies | Where-Object { -not $_.StartsWith($tabbed) })
    Assert-Rig ($ordinary.Count -eq 0) "$($rig.Name): no local copy of a mirror with ordinary paths $when ($($ordinary -join ', '))"
    $odd = @($copies | Where-Object { $_.StartsWith($tabbed) })
    Assert-Rig ($odd.Count -eq 0) "$($rig.Name): no local copy of the mirror whose paths hold a tab, which 2.x stores as another character, $when ($($odd -join ', '))"
}

try {
    $leader = New-Instance 'restart-leader' '2.26.3-x64'
    [void](Add-Playlist $leader 'Big' @(0..2499 | ForEach-Object { 'file://D:\Music\Restart\Big\{0:D5}.flac' -f $_ }))
    [void](Add-Playlist $leader 'Small' (Tracks 'Restart\Small' (1..3)))
    Write-Rig '---- a playlist with a control character, a tab, in each path: 2.x does not keep such a path as it is'
    [void](Add-Playlist $leader $tabbed @(0..499 | ForEach-Object { "file://D:\Music\Restart\Tab`there\{0:D5}.flac" -f $_ }))
    Set-Leader $leader $port

    $followers = @(foreach ($build in '2.26.3-x64', '2.26.3-x86', '1.6.20') { New-Instance "restart-$build" $build })
    foreach ($rig in $followers) { Set-Follower $rig $port -Quick }
    foreach ($rig in $followers) { Assert-Rig (Wait-RigUntil { (Get-Count $rig 'Big') -eq 2500 -and (Get-Count $rig 'Small') -eq 3 -and (Get-Count $rig $tabbed) -eq 500 } 60) "$($rig.Name) mirrors Big, Small and '$tabbed'" }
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
        Assert-Whole $rig 'after a clean restart'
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
        Add-Unison $rig
        Assert-Rig ((Start-Rig $rig) -ge 0) "$($rig.Name) started with the component after a second kill"
    }
    Start-Sleep -Seconds 10
    foreach ($rig in $followers) {
        Save-Dump $rig 'after-kill-with-component'
        Assert-Whole $rig 'after the kills'
    }
    foreach ($rig in @($leader) + $followers) { [void](Stop-Rig $rig) }
} catch {
    Assert-Rig $false "restart stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'restart-stopped.png')
} finally {
    Complete-RigRun $Out
}

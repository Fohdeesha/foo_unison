#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [Parameter(Mandatory = $true)][string]$MainAddress,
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
$idStatus = 1106
$idMain = 1109
$idSearch = 1110
$idAddress = 1112
$mirrorProperty = '9B526E5C-C5B7-4FE6-B2E7-C4DDFC882998'
$ignored = @('selection', 'library viewer selection')

function Note($text) { Write-Rig "note: $text" }

function Read-Lists([string[]]$lines) {
    $lists = New-Object System.Collections.Generic.List[object]
    $current = $null
    foreach ($line in $lines) {
        if ($line.StartsWith("P`t")) {
            $parts = $line -split "`t"
            $current = [pscustomobject]@{ Name = $parts[2]; Mirror = $false; Entries = New-Object System.Collections.Generic.List[string] }
            $lists.Add($current)
        } elseif ($line.StartsWith("X`t") -and $current) {
            $current.Mirror = $true
        } elseif ($line.StartsWith("E`t") -and $current) {
            $current.Entries.Add($line)
        }
    }
    return ,$lists.ToArray()
}

function Get-Lists($rig) {
    return ,(Read-Lists (Invoke-Driver $rig 'dump' @($mirrorProperty) 120))
}

function Get-Truth {
    $file = Join-Path $Out 'truth.txt'
    $result = Invoke-Client @('fetch', $MainAddress, "$Port", $file)
    if (@($result | Where-Object { $_ -like "result`tok*" }).Count -ne 1) { return $null }
    return ,@((Read-Lists ([IO.File]::ReadAllLines($file))) | Where-Object { $ignored -notcontains $_.Name.ToLowerInvariant() })
}

function Add-Playlist($rig, [string]$name, [string[]]$paths) {
    $index = (Invoke-Driver $rig 'create' @($name))[0]
    $entries = $paths | ForEach-Object { "0`t$_" }
    [void](Invoke-Driver $rig 'additems' (@($index, 'end') + $entries))
}

$rigs = @()
try {
    if ($Blocked) {
        $found = Invoke-Client @('discover', "$Port", '1500')
        $answers = @($found | Where-Object { $_ -like "A`t*" })
        Assert-Rig ($answers.Count -eq 0) "with the leader's firewall closed, a broadcast from $env:COMPUTERNAME gets no answer ($($found -join ' | ' -replace "`t", ' '))"
        foreach ($definition in @(@{ name = 'lan-follower-1.6.20'; installer = 'foobar2000_v1.6.20.exe'; platform = 'Win32' }, @{ name = 'lan-follower-2.26.3-x64'; installer = 'foobar2000-x64_v2.26.3.exe'; platform = 'x64' })) {
            $rig = New-Rig -Root (Join-Path $root 'rigs') -Name $definition.name -Installer (Join-Path $root "cache\$($definition.installer)") -Platform $definition.platform
            Add-RigComponent $rig (Join-Path $root "build\bin\$($definition.platform)\foo_unison_testdriver.dll")
            Add-RigComponent $rig (Join-Path $root "build\bin\$($definition.platform)\foo_unison.dll")
            Assert-Rig ((Start-Rig $rig) -ge 0) "$($definition.name) started"
            Assert-Rig (Close-RigFirstRunDialog $rig) "$($definition.name): closed the first-run appearance dialog"
            $rigs += $rig
            Assert-Rig (Open-UnisonPage $rig) "$($rig.Name): the Unison page opens"
            Assert-Rig (Set-PageChoice $rig $idRole 2) "$($rig.Name): follower role chosen"
            Start-Sleep -Seconds 6
            Assert-Rig ((Get-PageChoiceCount $rig $idMain) -eq 1) "$($rig.Name): the search lists no leader: '$(Get-PageText $rig $idStatus)'"
            Save-RigWindowShot $rig 'Preferences' (Join-Path $Out "$($rig.Name)-search-blocked.png")
            Assert-Rig ((Set-PageText $rig $idAddress "${MainAddress}:$Port") -and (Push-RigApply $rig)) "$($rig.Name): the leader's address typed in, Apply"
            $explained = Wait-RigUntil { (Get-PageText $rig $idStatus) -like 'Not connected to *' } 40
            Assert-Rig $explained "$($rig.Name): the page says it cannot reach the leader: '$(Get-PageText $rig $idStatus)'"
            Save-RigWindowShot $rig 'Preferences' (Join-Path $Out "$($rig.Name)-not-connected.png")
            Assert-Rig (Close-UnisonPage $rig) "$($rig.Name): the page closes"
            $stopped = Stop-Rig $rig
            Assert-Rig $stopped.Clean "$($rig.Name) closes cleanly while it cannot reach the leader ($($stopped.Milliseconds) ms, exit code $($stopped.ExitCode))"
        }
        return
    }
    $found = Invoke-Client @('discover', "$Port", '1500')
    $answers = @($found | Where-Object { $_ -like "A`t*" })
    Assert-Rig ($answers.Count -ge 1 -and ($answers[0] -split "`t")[1] -eq $MainAddress) "a broadcast from $env:COMPUTERNAME is answered by the leader at ${MainAddress}: $($found -join ' | ' -replace "`t", ' ')"

    $definitions = @(
        @{ name = 'lan-follower-1.6.20'; installer = 'foobar2000_v1.6.20.exe'; platform = 'Win32' },
        @{ name = 'lan-follower-2.26.3-x64'; installer = 'foobar2000-x64_v2.26.3.exe'; platform = 'x64' }
    )
    foreach ($definition in $definitions) {
        $rig = New-Rig -Root (Join-Path $root 'rigs') -Name $definition.name -Installer (Join-Path $root "cache\$($definition.installer)") -Platform $definition.platform
        Add-RigComponent $rig (Join-Path $root "build\bin\$($definition.platform)\foo_unison_testdriver.dll")
        Add-RigComponent $rig (Join-Path $root "build\bin\$($definition.platform)\foo_unison.dll")
        Assert-Rig ((Start-Rig $rig) -ge 0) "$($definition.name) started"
        Assert-Rig (Close-RigFirstRunDialog $rig) "$($definition.name): closed the first-run appearance dialog"
        $rigs += $rig
        Add-Playlist $rig 'Mine' @('file://D:\Music\Follower\mine 1.flac', 'file://D:\Music\Follower\mine 2.flac')
        $rig | Add-Member -NotePropertyName Own -NotePropertyValue (Get-Lists $rig) -Force

        Assert-Rig (Open-UnisonPage $rig) "$($rig.Name): the Unison page opens"
        Assert-Rig ((Set-PageChoice $rig $idRole 2) -and (Set-PageText $rig $idName "Follower $($definition.name) on $env:COMPUTERNAME")) "$($rig.Name): follower role chosen"
        $listed = Wait-RigUntil { (Get-PageChoiceCount $rig $idMain) -ge 2 } 6
        if (-not $listed) {
            [void](Push-PageButton $rig $idSearch)
            $listed = Wait-RigUntil { (Get-PageChoiceCount $rig $idMain) -ge 2 } 8
        }
        Assert-Rig $listed "$($rig.Name): the search lists a leader ($(Get-PageChoiceCount $rig $idMain) entries; '$(Get-PageText $rig $idStatus)')"
        Assert-Rig (Set-PageChoice $rig $idMain 1) "$($rig.Name): the found leader picked"
        $address = Get-PageText $rig $idAddress
        Assert-Rig ($address -eq "${MainAddress}:$Port") "$($rig.Name): the address box was filled in from the search: '$address'"
        Assert-Rig (Push-RigApply $rig) "$($rig.Name): Apply pressed"
        $connected = Wait-RigUntil { (Get-PageText $rig $idStatus) -like 'Connected to "Main on *' } 30
        Assert-Rig $connected "$($rig.Name): connected: '$(Get-PageText $rig $idStatus)'"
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
        $truth = Get-Truth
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
        $own = @((Get-Lists $rig) | Where-Object { $_.Name -eq 'Mine' -and -not $_.Mirror })
        Assert-Rig ($own.Count -eq 1 -and $own[0].Entries.Count -eq 2) "$($rig.Name): its own playlist is untouched"
        $stopped = Stop-Rig $rig
        Assert-Rig $stopped.Clean "$($rig.Name) closes cleanly ($($stopped.Milliseconds) ms, exit code $($stopped.ExitCode))"
        Assert-Rig ((Get-RigCrashReports $rig).Count -eq 0) "$($rig.Name): no crash report"
    }
} catch {
    Assert-Rig $false "scenario stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
} finally {
    foreach ($rig in $rigs) { Stop-RigHard $rig }
    Complete-RigRun $Out
}

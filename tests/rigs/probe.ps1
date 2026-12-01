#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [switch]$PathsOnly
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$cache = Join-Path $root 'cache'
$bin = Join-Path $root 'build\bin'

function Note($text) { Write-Rig "note: $text" }

function ConvertTo-Hex([byte[]]$bytes) {
    return (($bytes | ForEach-Object { $_.ToString('x2') }) -join '')
}

function Get-Utf8([string]$text) {
    return [Text.Encoding]::UTF8.GetBytes($text)
}

function Join-Bytes([byte[]]$a, [byte[]]$b, [byte[]]$c) {
    $all = New-Object byte[] ($a.Length + $b.Length + $c.Length)
    [Array]::Copy($a, 0, $all, 0, $a.Length)
    [Array]::Copy($b, 0, $all, $a.Length, $b.Length)
    [Array]::Copy($c, 0, $all, $a.Length + $b.Length, $c.Length)
    return , $all
}

function Restart-Killed($rig) {
    Stop-RigHard $rig
    Start-Sleep -Milliseconds 300
    Assert-Rig ((Start-Rig $rig) -ge 0) "$($rig.Name) started after the kill"
}

function Get-Value($rig, [string]$verb, [string[]]$arguments) {
    $line = (Invoke-Driver $rig $verb $arguments)[0]
    return ($line -replace "^value`t", '')
}

function Test-Settings($rig, [string]$label, [bool]$v2) {
    Write-Rig "---- $label, settings after a kill"
    $cases = @(
        @{ name = 'cfg alone, kill 1 s later'; value = 'a1'; save = $false; wait = 1000 },
        @{ name = 'cfg, save, kill at once'; value = 'b1'; save = $true; wait = 0 },
        @{ name = 'cfg, save, kill 1 s later'; value = 'c1'; save = $true; wait = 1000 },
        @{ name = 'cfg alone, kill 10 s later'; value = 'd1'; save = $false; wait = 10000 }
    )
    foreach ($case in $cases) {
        [void](Invoke-Driver $rig 'cfgset' @($case.value))
        if ($case.save) {
            $saved = (Invoke-Driver $rig 'saveconfig')[0] -replace "`t", ' '
            Note "${label}: saveconfig $saved"
        }
        if ($case.wait -gt 0) { Start-Sleep -Milliseconds $case.wait }
        Restart-Killed $rig
        $value = Get-Value $rig 'cfgget' @()
        Note "${label}: $($case.name): wrote $($case.value), read back '$value'"
    }
    if (-not $v2) { return }
    $stores = @(
        @{ name = 'store, kill at once'; key = 'unison.probe.a'; value = 's1'; wait = 0 },
        @{ name = 'store, kill 300 ms later'; key = 'unison.probe.b'; value = 's2'; wait = 300 },
        @{ name = 'store, kill 1 s later'; key = 'unison.probe.c'; value = 's3'; wait = 1000 },
        @{ name = 'store, kill 5 s later'; key = 'unison.probe.d'; value = 's4'; wait = 5000 }
    )
    foreach ($case in $stores) {
        $set = (Invoke-Driver $rig 'storeset' @($case.key, $case.value))[0] -replace "`t", ' '
        if ($case.wait -gt 0) { Start-Sleep -Milliseconds $case.wait }
        Restart-Killed $rig
        $value = Get-Value $rig 'storeget' @($case.key)
        Note "${label}: $($case.name): $set, read back '$value'"
    }
}

function Get-Paths {
    $prefix = Get-Utf8 'file://C:\Probe\'
    $suffix = Get-Utf8 '.flac'
    $paths = [ordered]@{}
    foreach ($code in 1..31 + 127) {
        $paths["control $('{0:x2}' -f $code)"] = Join-Bytes $prefix ([byte[]](0x63, $code, 0x64)) $suffix
    }
    $paths['invalid ff'] = Join-Bytes $prefix ([byte[]](0x61, 0xff, 0x62)) $suffix
    $paths['lone 80'] = Join-Bytes $prefix ([byte[]](0x61, 0x80, 0x62)) $suffix
    $paths['overlong c0af'] = Join-Bytes $prefix ([byte[]](0x61, 0xc0, 0xaf, 0x62)) $suffix
    $paths['surrogate eda080'] = Join-Bytes $prefix ([byte[]](0x61, 0xed, 0xa0, 0x80, 0x62)) $suffix
    $paths['cut e282'] = Join-Bytes $prefix ([byte[]](0x61, 0xe2, 0x82)) $suffix
    $paths['nfd e+0301'] = Join-Bytes $prefix (Get-Utf8 ("e" + [char]0x301 + "x")) $suffix
    $paths['nfc e9'] = Join-Bytes $prefix (Get-Utf8 ([string][char]0xe9 + "x")) $suffix
    $paths['emoji'] = Join-Bytes $prefix ([byte[]](0xf0, 0x9f, 0x98, 0x80)) $suffix
    $paths['trailing space'] = Get-Utf8 'file://C:\Probe\trail.flac '
    $paths['trailing dot'] = Get-Utf8 'file://C:\Probe\trail.'
    $paths['upper scheme'] = Get-Utf8 'FILE://C:\Probe\upper.flac'
    $paths['forward slashes'] = Get-Utf8 'file://C:/Probe/forward.flac'
    $paths['three slashes'] = Get-Utf8 'file:///C:/Probe/three.flac'
    $paths['no scheme'] = Get-Utf8 'C:\Probe\noscheme.flac'
    $paths['unc'] = Get-Utf8 'file://\\server\share\unc.flac'
    $paths['http space'] = Get-Utf8 'http://example.com/a b.mp3'
    $paths['double backslash'] = Get-Utf8 'file://C:\Probe\\double.flac'
    $paths['dot segment'] = Get-Utf8 'file://C:\Probe\.\dot.flac'
    $paths['long 3000'] = Get-Utf8 ('file://C:\Probe\' + ('x' * 3000) + '.flac')
    return $paths
}

function Get-HexPaths($rig, $index) {
    $lines = Invoke-Driver $rig 'dumphex' @("$index") 30
    $paths = @()
    foreach ($line in $lines) { $paths += ($line -split "`t")[2] }
    return , $paths
}

function Test-Paths($rig, [string]$label, [bool]$v2) {
    Write-Rig "---- $label, paths after a restart"
    $paths = Get-Paths
    $index = (Invoke-Driver $rig 'create' @('Paths'))[0]
    $written = @()
    foreach ($key in $paths.Keys) {
        $hex = ConvertTo-Hex $paths[$key]
        [void](Invoke-Driver $rig 'addhex' @("$index", '0', $hex))
        $written += , @($key, $hex)
    }
    $before = Get-HexPaths $rig $index
    $stopped = Stop-Rig $rig
    Assert-Rig $stopped.Clean "$label closed cleanly"
    Assert-Rig ((Start-Rig $rig) -ge 0) "$label started again"
    $after = Get-HexPaths $rig $index
    Note "${label}: $($written.Count) written, $($before.Count) in memory, $($after.Count) after the restart"
    for ($i = 0; $i -lt $written.Count; $i++) {
        $key = $written[$i][0]
        $sent = $written[$i][1]
        $memory = if ($i -lt $before.Count) { $before[$i] } else { '(none)' }
        $reloaded = if ($i -lt $after.Count) { $after[$i] } else { '(none)' }
        if ($memory -eq $sent -and $reloaded -eq $sent) { continue }
        Note "${label}: path '$key' sent $sent, in memory $memory, after restart $reloaded"
    }
    if ($v2) {
        Start-Sleep -Seconds 10
        Restart-Killed $rig
        $killed = Get-HexPaths $rig $index
        $same = ($killed -join ',') -eq ($after -join ',')
        Note "${label}: after a kill 10 s later the paths are $(if ($same) { 'as after the restart' } else { 'different: ' + ($killed -join ',') })"
    }
}

$definitions = @(
    @{ name = '2.26.3-x64'; installer = 'foobar2000-x64_v2.26.3.exe'; platform = 'x64'; v2 = $true },
    @{ name = '2.26.3-x86'; installer = 'foobar2000_v2.26.3.exe'; platform = 'Win32'; v2 = $true },
    @{ name = '1.6.20'; installer = 'foobar2000_v1.6.20.exe'; platform = 'Win32'; v2 = $false }
)
try {
    foreach ($definition in $definitions) {
        $rig = New-Rig -Root (Join-Path $root 'rigs') -Name "probe-$($definition.name)" -Installer (Join-Path $cache $definition.installer) -Platform $definition.platform
        Add-RigComponent $rig (Join-Path $bin "$($definition.platform)\foo_unison_testdriver.dll")
        try {
            Assert-Rig ((Start-Rig $rig) -ge 0) "$($rig.Name) started"
            Assert-Rig (Close-RigFirstRunDialog $rig) "$($rig.Name): closed the first-run appearance dialog"
            if (-not $PathsOnly) { Test-Settings $rig $definition.name $definition.v2 }
            Test-Paths $rig $definition.name $definition.v2
        } finally {
            Stop-RigHard $rig
        }
    }
} catch {
    Assert-Rig $false "probe stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
} finally {
    Complete-RigRun $Out
}

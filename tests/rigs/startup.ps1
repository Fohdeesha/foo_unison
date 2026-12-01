#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$cache = Join-Path $root 'cache'
$bin = Join-Path $root 'build\bin'

function Note($text) { Write-Rig "note: $text" }

function Add-Set($rig, [string]$name, [int]$count) {
    $file = Join-Path $Out "$($rig.Name)-$name.txt"
    $lines = for ($i = 0; $i -lt $count; $i++) { "0`tfile://D:\Music\Startup\$name\{0:D5}.flac" -f $i }
    [IO.File]::WriteAllLines($file, [string[]]$lines, (New-Object Text.UTF8Encoding $false))
    $index = (Invoke-Driver $rig 'create' @($name))[0]
    [void](Invoke-Driver $rig 'additemsfile' @("$index", 'end', $file) 120)
}

$definitions = @(
    @{ name = '2.26.3-x64'; installer = 'foobar2000-x64_v2.26.3.exe'; platform = 'x64' },
    @{ name = '2.26.3-x86'; installer = 'foobar2000_v2.26.3.exe'; platform = 'Win32' },
    @{ name = '1.6.20'; installer = 'foobar2000_v1.6.20.exe'; platform = 'Win32' }
)
try {
    foreach ($definition in $definitions) {
        $rig = New-Rig -Root (Join-Path $root 'rigs') -Name "startup-$($definition.name)" -Installer (Join-Path $cache $definition.installer) -Platform $definition.platform
        Add-RigComponent $rig (Join-Path $bin "$($definition.platform)\foo_unison_testdriver.dll")
        try {
            Assert-Rig ((Start-Rig $rig) -ge 0) "$($rig.Name) started"
            Assert-Rig (Close-RigFirstRunDialog $rig) "$($rig.Name): closed the first-run appearance dialog"
            Add-Set $rig 'Big' 2500
            Add-Set $rig 'Mid' 30
            Add-Set $rig 'Tiny' 3
            foreach ($attempt in 1, 2, 3) {
                $stopped = Stop-Rig $rig
                Assert-Rig $stopped.Clean "$($rig.Name) closed cleanly"
                Assert-Rig ((Start-Rig $rig) -ge 0) "$($rig.Name) started again ($attempt)"
                Start-Sleep -Milliseconds 500
                foreach ($line in (Invoke-Driver $rig 'startup' @() 30)) { Note "$($definition.name) start ${attempt}: $($line -replace "`t", ' | ')" }
            }
        } finally {
            Stop-RigHard $rig
        }
    }
} catch {
    Assert-Rig $false "startup stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
} finally {
    Complete-RigRun $Out
}

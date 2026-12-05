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
$music = Join-Path $root 'rigs\casepaths-music'

function Note($text) { Write-Rig "note: $text" }

function Get-Paths($rig, [string]$name) {
    $lines = Invoke-Driver $rig 'dump' @()
    $paths = @()
    $inside = $false
    foreach ($line in $lines) {
        if ($line.StartsWith("P`t")) { $inside = (($line -split "`t")[2] -ceq $name); continue }
        if ($inside -and $line.StartsWith("E`t")) { $paths += (($line -split "`t", 3)[2]) }
    }
    return , $paths
}

$definitions = @(
    @{ name = '1.6.20'; installer = 'foobar2000_v1.6.20.exe'; platform = 'Win32' },
    @{ name = '2.26.3-x86'; installer = 'foobar2000_v2.26.3.exe'; platform = 'Win32' }
)
try {
    New-Item -ItemType Directory -Force (Join-Path $music 'Mixed Case') | Out-Null
    [IO.File]::WriteAllBytes((Join-Path $music 'Mixed Case\Track One.wav'), (New-Object byte[] 100))
    $existing = Join-Path $music 'Mixed Case\Track One.wav'
    foreach ($definition in $definitions) {
        Write-Rig "---- $($definition.name)"
        $rig = New-Rig -Root (Join-Path $root 'rigs') -Name "casepaths-$($definition.name)" -Installer (Join-Path $cache $definition.installer) -Platform $definition.platform
        Add-RigComponent $rig (Join-Path $bin "$($definition.platform)\foo_unison_testdriver.dll")
        try {
            Assert-Rig ((Start-Rig $rig) -ge 0) "$($definition.name) started"
            [void](Close-RigFirstRunDialog $rig)
            $first = "file://$existing"
            $second = "file://" + $existing.ToUpperInvariant()
            $third = "file://" + $existing.ToLowerInvariant()
            $missingFirst = 'file://Q:\No Such\Folder\Song.flac'
            $missingSecond = 'file://q:\NO SUCH\folder\SONG.flac'
            foreach ($case in @(@{ name = 'A'; paths = @($first, $missingFirst) }, @{ name = 'B'; paths = @($second, $missingSecond) }, @{ name = 'C'; paths = @($third) })) {
                $index = (Invoke-Driver $rig 'create' @($case.name))[0]
                [void](Invoke-Driver $rig 'additems' (@("$index", 'end') + @($case.paths | ForEach-Object { "0`t$_" })))
            }
            $a = Get-Paths $rig 'A'
            $b = Get-Paths $rig 'B'
            $c = Get-Paths $rig 'C'
            Note "$($definition.name) A sent [$first | $missingFirst] read back [$($a -join ' | ')]"
            Note "$($definition.name) B sent [$second | $missingSecond] read back [$($b -join ' | ')]"
            Note "$($definition.name) C sent [$third] read back [$($c -join ' | ')]"
            $sameB = ($b.Count -eq 2 -and $b[0] -ceq ($second -replace '\\', '\\') -and $b[1] -ceq ($missingSecond -replace '\\', '\\'))
            Note "$($definition.name): a second spelling comes back as sent: $sameB"
            Assert-Rig ($a.Count -eq 2 -and $b.Count -eq 2 -and $c.Count -eq 1) "$($definition.name): all paths were added"
            $stopped = Stop-Rig $rig
            Assert-Rig $stopped.Clean "$($definition.name) closed cleanly"
        } finally {
            Stop-RigHard $rig
        }
    }
} catch {
    Assert-Rig $false "casepaths stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
} finally {
    Remove-Item $music -Recurse -Force -ErrorAction SilentlyContinue
    Complete-RigRun $Out
}

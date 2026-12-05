#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [string]$Install = 'C:\Program Files (x86)\foobar2000'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$base = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$queue = Join-Path $base 'queue'
New-Item -ItemType Directory -Force $queue | Out-Null
$profileDir = Join-Path $env:APPDATA 'foobar2000'
$rig = [pscustomobject]@{
    Name = 'installed'
    Dir = $Install
    Exe = Join-Path $Install 'foobar2000.exe'
    Profile = $profileDir
    Driver = Join-Path $profileDir 'unison-testdriver'
    Platform = 'Win32'
    Process = $null
    Counter = 0
}

$code = '[StructLayout(LayoutKind.Sequential)] struct Info { public uint Size; public uint Time; } [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref Info info); public static long Seconds() { var info = new Info(); info.Size = 8; if (!GetLastInputInfo(ref info)) return -1; return (long)(unchecked((uint)Environment.TickCount - info.Time) / 1000); }'
Add-Type -MemberDefinition $code -Name IdleProbe -Namespace UnisonTwoPc

function Get-IdleSeconds { return [UnisonTwoPc.IdleProbe]::Seconds() }

Write-Rig ("agent started as {0}, session {1}, process {2}" -f [Security.Principal.WindowsIdentity]::GetCurrent().Name, (Get-Process -Id $PID).SessionId, $PID)
[IO.File]::WriteAllText((Join-Path $queue 'agent.ready'), "$PID")

for (;;) {
    if (Test-Path (Join-Path $queue 'quit')) { break }
    $steps = @(Get-ChildItem $queue -Filter '*.ps1' | Sort-Object Name)
    if ($steps.Count -eq 0) {
        Start-Sleep -Milliseconds 200
        continue
    }
    foreach ($step in $steps) {
        $answer = Join-Path $queue ($step.BaseName + '.txt')
        $partial = $answer + '.new'
        Write-Rig "step $($step.Name)"
        $text = ''
        $watch = [Diagnostics.Stopwatch]::StartNew()
        try {
            $text = (. $step.FullName 2>&1 | Out-String -Width 400)
        } catch {
            $text = "ERROR: $($_.Exception.Message) at line $($_.InvocationInfo.ScriptLineNumber)`r`n$($_.ScriptStackTrace)"
        }
        $text += "`r`n[step took {0:N1} s]" -f $watch.Elapsed.TotalSeconds
        Remove-Item $step.FullName -Force -ErrorAction SilentlyContinue
        [IO.File]::WriteAllText($partial, $text, (New-Object Text.UTF8Encoding $false))
        Move-Item $partial $answer -Force
    }
}
Remove-Item (Join-Path $queue 'agent.ready') -Force -ErrorAction SilentlyContinue
Write-Rig 'agent stopped'

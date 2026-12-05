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
$agentQueue = Join-Path $base 'queue'
New-Item -ItemType Directory -Force $agentQueue | Out-Null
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
[IO.File]::WriteAllText((Join-Path $agentQueue 'agent.ready'), "$PID")

for (;;) {
    if (Test-Path (Join-Path $agentQueue 'quit')) { break }
    $agentFiles = @(Get-ChildItem $agentQueue -Filter '*.ps1' | Sort-Object Name)
    if ($agentFiles.Count -eq 0) {
        Start-Sleep -Milliseconds 200
        continue
    }
    foreach ($agentFile in $agentFiles) {
        $agentPath = $agentFile.FullName
        $agentName = $agentFile.Name
        $agentAnswer = Join-Path $agentQueue ($agentFile.BaseName + '.txt')
        Write-Rig "step $agentName"
        $agentText = ''
        $agentClock = [Diagnostics.Stopwatch]::StartNew()
        try {
            $agentText = (. $agentPath 2>&1 | Out-String -Width 400)
        } catch {
            $agentText = "ERROR: $($_.Exception.Message) at line $($_.InvocationInfo.ScriptLineNumber)`r`n$($_.ScriptStackTrace)"
        }
        $agentText += "`r`n[step took {0:N1} s]" -f $agentClock.Elapsed.TotalSeconds
        Remove-Item $agentPath -Force -ErrorAction SilentlyContinue
        [IO.File]::WriteAllText($agentAnswer + '.new', $agentText, (New-Object Text.UTF8Encoding $false))
        for ($agentTry = 1; ; $agentTry++) {
            try {
                Move-Item ($agentAnswer + '.new') $agentAnswer -Force -ErrorAction Stop
                break
            } catch {
                Write-Rig "answer of $agentName not moved yet (attempt $agentTry): $($_.Exception.Message)"
                if ($agentTry -ge 100) { break }
                Start-Sleep -Milliseconds 200
            }
        }
    }
}
Remove-Item (Join-Path $agentQueue 'agent.ready') -Force -ErrorAction SilentlyContinue
Write-Rig 'agent stopped'

#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][ValidateSet('studio', 'robot')][string]$Pc,
    [ValidateSet('prepare', 'start', 'step', 'stop', 'shell', 'fetch')][string]$Action = 'step',
    [string]$Path = '',
    [string]$Command = '',
    [int]$TimeoutSeconds = 900,
    [string]$Key = (Join-Path $env:USERPROFILE '.ssh\egm-vm-testing.key')
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'common.psm1') -Force

$root = Split-Path -Parent $PSScriptRoot
$hosts = @{ studio = 'studio@192.168.1.55'; robot = 'jon@192.168.1.90' }
$target = $hosts[$Pc]
$far = 'C:\work\foo_unison-twopc'
$farUnix = 'C:/work/foo_unison-twopc'
$taskName = 'foo_unison-twopc-agent'
Initialize-Tools 'foo_unison-twopc' $Key

switch ($Action) {
    'prepare' {
        [void](Get-Remote $target "foreach (`$folder in 'tests\rigs', 'queue', 'bin', 'results') { New-Item -ItemType Directory -Force (Join-Path '$far' `$folder) | Out-Null }; 'ok'")
        foreach ($file in 'Rig.psm1', 'twopc-agent.ps1') { Send-File $target (Join-Path $root "tests\rigs\$file") "$farUnix/tests/rigs/$file" }
        if ($Path) {
            foreach ($file in ($Path -split ';')) { Send-File $target $file "$farUnix/bin/$(Split-Path -Leaf $file)" }
        }
        Get-Remote $target "Get-ChildItem $far\bin, $far\tests -Recurse -File | ForEach-Object { `$_.FullName + ' ' + `$_.Length + ' ' + (Get-FileHash -LiteralPath `$_.FullName -Algorithm SHA256).Hash.Substring(0, 16) }"
    }
    'start' {
        $arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File $far\tests\rigs\twopc-agent.ps1 -Out $far\results\agent"
        $text = "Remove-Item $far\queue\quit, $far\queue\agent.ready -Force -ErrorAction SilentlyContinue; " +
            "`$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '$arguments' -WorkingDirectory '$far'; " +
            "`$principal = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Limited; " +
            "`$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 12); " +
            "Register-ScheduledTask -TaskName $taskName -Action `$action -Principal `$principal -Settings `$settings -Force | Out-Null; Start-ScheduledTask -TaskName $taskName; " +
            "`$deadline = (Get-Date).AddSeconds(60); while (-not (Test-Path $far\queue\agent.ready) -and (Get-Date) -lt `$deadline) { Start-Sleep -Milliseconds 300 }; " +
            "if (Test-Path $far\queue\agent.ready) { 'agent ready, process ' + (Get-Content $far\queue\agent.ready) } else { 'agent did not start: ' + (Get-ScheduledTaskInfo -TaskName $taskName).LastTaskResult }"
        Get-Remote $target $text
    }
    'stop' {
        $text = "New-Item -ItemType File -Force $far\queue\quit | Out-Null; " + (Get-TaskWait $taskName 30) +
            "`$state = (Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue).State; Unregister-ScheduledTask -TaskName $taskName -Confirm:`$false -ErrorAction SilentlyContinue; 'agent task was ' + `$state + ', removed'"
        Get-Remote $target $text
    }
    'shell' {
        Get-Remote $target $Command
    }
    'fetch' {
        $local = Join-Path $root "build\twopc\$Pc"
        New-Item -ItemType Directory -Force $local | Out-Null
        if (-not (Receive-File $target "$farUnix/results/$Command" $local)) { throw "fetching $Command from $Pc failed" }
        Get-ChildItem (Join-Path $local (Split-Path -Leaf $Command)) -Recurse -File | ForEach-Object { $_.FullName }
    }
    'step' {
        $body = if ($Path) { [IO.File]::ReadAllText($Path) } else { $Command }
        $name = (Get-Date -Format 'HHmmss') + '-' + [Guid]::NewGuid().ToString('N').Substring(0, 6)
        $file = Join-Path $env:TEMP "twopc-$name.ps1"
        [IO.File]::WriteAllText($file, $body, (New-Object Text.UTF8Encoding $true))
        try {
            Send-File $target $file "$farUnix/queue/$name.ps1.new"
        } finally {
            Remove-Item $file -Force -ErrorAction SilentlyContinue
        }
        [void](Get-Remote $target "Move-Item $far\queue\$name.ps1.new $far\queue\$name.ps1; 'ok'")
        $wait = "`$deadline = (Get-Date).AddSeconds($TimeoutSeconds); while (-not (Test-Path $far\queue\$name.txt)) { if ((Get-Date) -gt `$deadline) { 'TIMEOUT waiting for the step'; exit 3 }; if (-not (Test-Path $far\queue\agent.ready)) { 'AGENT NOT RUNNING'; exit 4 }; Start-Sleep -Milliseconds 300 }; " +
            "[Console]::OutputEncoding = [Text.Encoding]::UTF8; [IO.File]::ReadAllText('$far\queue\$name.txt', [Text.Encoding]::UTF8); Remove-Item $far\queue\$name.txt -Force"
        $previous = [Console]::OutputEncoding
        [Console]::OutputEncoding = [Text.Encoding]::UTF8
        try {
            Invoke-Ssh $target $wait
        } finally {
            [Console]::OutputEncoding = $previous
        }
    }
}

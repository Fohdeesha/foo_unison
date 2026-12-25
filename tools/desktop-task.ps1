#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Name,
    [Parameter(Mandatory = $true)][string]$Script,
    [Parameter(Mandatory = $true)][string]$Out,
    [string]$ScriptArguments = '',
    [int]$TimeoutSeconds = 600
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$root = Split-Path -Parent $PSScriptRoot
if (-not (Test-Path $Script)) { Write-Host "no such script: $Script"; exit 2 }
$parseErrors = $null
$parseTokens = $null
[void][Management.Automation.Language.Parser]::ParseFile($Script, [ref]$parseTokens, [ref]$parseErrors)
if ($parseErrors.Count -gt 0) {
    foreach ($parseError in $parseErrors) { Write-Host "$Script line $($parseError.Extent.StartLineNumber): $($parseError.Message)" }
    exit 2
}
if (Test-Path $Out) { Remove-Item $Out -Recurse -Force }
New-Item -ItemType Directory -Force $Out | Out-Null

$arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Script`" -Out `"$Out`" $ScriptArguments"
$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arguments -WorkingDirectory $root
$principal = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -Priority 4 -ExecutionTimeLimit (New-TimeSpan -Seconds ($TimeoutSeconds + 120))
$scheduler = New-Object -ComObject Schedule.Service
$scheduler.Connect()
$running = 4
Register-ScheduledTask -TaskName $Name -Action $action -Principal $principal -Settings $settings -Force | Out-Null

$code = 0
try {
    Start-ScheduledTask -TaskName $Name
    $done = Join-Path $Out 'DONE'
    $log = Join-Path $Out 'rig.log'
    $shown = 0
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    $lookAgain = (Get-Date).AddSeconds(10)
    while (-not (Test-Path $done)) {
        if ((Get-Date) -gt $deadline) {
            Write-Host "TIMEOUT after $TimeoutSeconds s waiting for $done"
            $code = 3
            break
        }
        Start-Sleep -Milliseconds 500
        if ((Get-Date) -gt $lookAgain) {
            $lookAgain = (Get-Date).AddSeconds(5)
            $task = $scheduler.GetFolder('\').GetTask($Name)
            if ($task.State -ne $running) {
                Start-Sleep -Seconds 2
                if (Test-Path $done) { break }
                Write-Host "the script ended without a result (task result $($task.LastTaskResult))"
                $code = 3
                break
            }
        }
        if (Test-Path $log) {
            $lines = @(Get-Content $log -Encoding UTF8)
            if ($lines.Count -gt $shown) {
                $lines[$shown..($lines.Count - 1)] | ForEach-Object { Write-Host $_ }
                $shown = $lines.Count
            }
        }
    }
    if (Test-Path $log) {
        $lines = @(Get-Content $log -Encoding UTF8)
        if ($lines.Count -gt $shown) { $lines[$shown..($lines.Count - 1)] | ForEach-Object { Write-Host $_ } }
    }
    if ($code -eq 0) {
        $result = (Get-Content $done -Raw).Trim()
        Write-Host "RESULT $result"
        if ($result -ne 'PASS') { $code = 1 }
    }
} finally {
    Stop-ScheduledTask -TaskName $Name -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $Name -Confirm:$false -ErrorAction SilentlyContinue
    $mine = @(Get-Process foobar2000 -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith("$root\", [StringComparison]::OrdinalIgnoreCase) })
    foreach ($process in $mine) {
        Write-Host "leftover foobar2000 pid $($process.Id) from $($process.Path), stopping it"
        Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
        if ($code -eq 0) { $code = 4 }
    }
}
exit $code

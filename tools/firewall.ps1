#requires -Version 5.1
param(
    [string]$Task = 'm0',
    [string]$VmHost = '192.168.1.93',
    [string]$Key = (Join-Path $env:USERPROFILE '.ssh\egm-vm-testing.key'),
    [string]$LockFolder = 'C:\work\LOCKS',
    [int]$RigTimeoutSeconds = 720,
    [string[]]$States = @('off', 'on-prompt', 'on-allowed', 'on-silent', 'service-disabled', 'bfe-stopped')
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'common.psm1') -Force

$root = Split-Path -Parent $PSScriptRoot
$who = "foo_unison-$Task"
$remote = "C:\work\$who"
$remoteUnix = "C:/work/$who"
$results = Join-Path $root 'build\vm\fw'
$target = "jon@$VmHost"
$failed = $false
$armed = $false
$servicesTouched = $false
$sayAlive = { [void](Invoke-Firewall $target $remote 'alive') }
Initialize-Tools $who $Key $LockFolder

function Restart-Vm {
    & $sayAlive
    Write-Step 'restarting the VM'
    [void](Read-Remote $target "powershell -NoProfile -ExecutionPolicy Bypass -File $remote\tools\firewall-remote.ps1 -Action reboot")
    Start-Sleep -Seconds 45
    $deadline = (Get-Date).AddMinutes(12)
    while (-not (Read-Remote $target 'hostname')) {
        if ((Get-Date) -ge $deadline) { throw 'the VM did not answer over ssh within 12 minutes of the restart' }
        Start-Sleep -Seconds 10
    }
    Write-Step 'ssh answers again'
    $deadline = (Get-Date).AddMinutes(5)
    do {
        & $sayAlive
        if ((Get-Date) -ge $deadline) { throw 'no desktop session on the VM within 5 minutes of the restart' }
        Start-Sleep -Seconds 10
        $desktop = Read-Remote $target '(Get-Process explorer -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -ne 0 } | Measure-Object).Count'
    } until ($desktop -match '^[1-9]')
    Write-Step 'the desktop session is back'
    Start-Sleep -Seconds 20
}

function Invoke-State([string]$state) {
    Write-Step "rig firewall, state $state"
    $job = Start-Remote $target "powershell -NoProfile -ExecutionPolicy Bypass -File $remote\tools\desktop-task.ps1 -Name $who -Script $remote\tests\rigs\firewall.ps1 -Out $remote\results\fw-$state -TimeoutSeconds $RigTimeoutSeconds -ScriptArguments '-State $state'"
    $code = Wait-Remote $job ($RigTimeoutSeconds + 180) 'FAIL|RESULT|TIMEOUT|note:|finished|leftover' $sayAlive
    [void](Receive-File $target "$remoteUnix/results/fw-$state" $results)
    if ($code -ne 0) { $script:failed = $true; Write-Step "state $state failed ($code)" }
}

try {
    if (Test-Path $results) { Remove-Item $results -Recurse -Force }
    New-Item -ItemType Directory -Force $results | Out-Null
    Enter-Locks @('win-build', 'win-desktop') 'firewall test (states changed, two restarts)' 0
    $built = (Get-Remote $target "(Test-Path $remote\build\package\foo_unison.fb2k-component) -and (Test-Path $remote\build\bin\x64\foo_unison_testdriver.dll) -and (Test-Path $remote\cache\foobar2000_v1.6.20.exe)") -join ''
    if ($built.Trim() -ne 'True') { throw "no build or installers in $remote; run tools\vm.ps1 -Build -Package and a scenario first" }
    foreach ($file in 'tools\firewall-remote.ps1', 'tools\firewall-guard.ps1', 'tools\desktop-task.ps1', 'tests\rigs\Rig.psm1', 'tests\rigs\firewall.ps1') {
        Send-File $target (Join-Path $root $file) "$remoteUnix/$($file.Replace('\', '/'))"
    }

    Save-Firewall $target $remote $results
    $armed = $true

    foreach ($state in $States) {
        switch ($state) {
            'off' { [void](Invoke-Firewall $target $remote 'off') }
            'on-prompt' { [void](Invoke-Firewall $target $remote 'on') }
            'on-allowed' {
                [void](Invoke-Firewall $target $remote 'on')
                $programs = @(foreach ($version in '1.6.20', '2.26.3-x64', '2.26.3-x86') { foreach ($role in 'main', 'follower') { "$remote\rigs\fw-on-allowed-$version-$role\foobar2000.exe" } }) -join ';'
                [void](Invoke-Firewall $target $remote 'allow' $programs)
            }
            'on-silent' { [void](Invoke-Firewall $target $remote 'on-silent') }
            'service-disabled' {
                [void](Invoke-Firewall $target $remote 'off')
                [void](Invoke-Firewall $target $remote 'clear-rules')
                $script:servicesTouched = $true
                [void](Invoke-Firewall $target $remote 'disable-service')
                Restart-Vm
                [void](Invoke-Firewall $target $remote 'report')
            }
            'bfe-stopped' {
                $script:servicesTouched = $true
                [void](Invoke-Firewall $target $remote 'stop-bfe')
                [void](Invoke-Firewall $target $remote 'report')
            }
            default { throw "unknown state $state" }
        }
        Invoke-State $state
        if ($state -like 'on*') { [void](Invoke-Firewall $target $remote 'clear-rules') }
    }
} catch {
    $failed = $true
    Write-Host "FAILED: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace
} finally {
    if ($armed) {
        try {
            Write-Step 'putting the firewall back as it was'
            if ($servicesTouched) {
                [void](Invoke-Firewall $target $remote 'restore')
                Restart-Vm
            }
            Restore-Firewall $target $remote $results
        } catch {
            $failed = $true
            Write-Host "RESTORE FAILED: $($_.Exception.Message). If the guard on the VM is still armed, it puts the saved state back on its own when contact is lost."
        }
    }
    Exit-Locks
}
if ($failed) { exit 1 }
exit 0

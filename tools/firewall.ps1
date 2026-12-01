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

$root = Split-Path -Parent $PSScriptRoot
$who = "foo_unison-$Task"
$remote = "C:\work\$who"
$remoteUnix = "C:/work/$who"
$results = Join-Path $root 'build\vm\fw'
$target = "jon@$VmHost"
$sshOptions = @('-i', $Key, '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=15', '-o', 'LogLevel=ERROR')
$held = @()
$failed = $false
$servicesTouched = $false
$before = @()

function Write-Step($text) {
    Write-Host ("==== {0} {1}" -f (Get-Date -Format 'HH:mm:ss'), $text)
}

function Get-Remote($command) {
    $output = & ssh @sshOptions $target $command
    if ($LASTEXITCODE -ne 0) { throw "remote command failed ($LASTEXITCODE): $command" }
    return $output
}

function Invoke-Firewall([string]$action, [string]$programs = '') {
    $command = "powershell -NoProfile -ExecutionPolicy Bypass -File $remote\tools\firewall-remote.ps1 -Action $action"
    if ($programs) { $command += " -Programs '$programs'" }
    $output = @(& ssh @sshOptions $target $command)
    $code = $LASTEXITCODE
    $output | ForEach-Object { Write-Host "    $_" }
    if ($code -ne 0) { throw "firewall action $action failed ($code)" }
    return ,$output
}

function Enter-Lock($name, $purpose) {
    $path = Join-Path $LockFolder $name
    try {
        New-Item -ItemType Directory -Path $path -ErrorAction Stop | Out-Null
    } catch {
        $holder = Get-Content (Join-Path $path 'holder.txt') -ErrorAction SilentlyContinue
        throw "lock $name is held: $holder"
    }
    Set-Content -Path (Join-Path $path 'holder.txt') -Value ("{0} {1} {2}" -f $who, (Get-Date -Format 's'), $purpose) -Encoding ascii
    $script:held += $name
    Write-Step "lock $name taken"
}

function Exit-Locks {
    foreach ($name in $script:held) {
        Rename-Item -Path (Join-Path $LockFolder $name) -NewName ("{0}.released-{1}-{2}" -f $name, $who, (Get-Date -Format 'MMdd-HHmmss'))
        Write-Step "lock $name released"
    }
    $script:held = @()
}

function Send-File($local, $remotePath) {
    & scp @sshOptions -q $local "${target}:$remotePath"
    if ($LASTEXITCODE -ne 0) { throw "scp failed for $local" }
}

function Wait-Back {
    Write-Step 'waiting for the VM to come back'
    Start-Sleep -Seconds 45
    $deadline = (Get-Date).AddMinutes(12)
    while ((Get-Date) -lt $deadline) {
        $answer = (& ssh @sshOptions $target 'hostname' 2>$null) -join ''
        if ($LASTEXITCODE -eq 0 -and $answer) { break }
        Start-Sleep -Seconds 10
    }
    if ((Get-Date) -ge $deadline) { throw 'the VM did not answer over ssh within 12 minutes of the restart' }
    Write-Step 'ssh answers again'
    [void](Invoke-Firewall 'alive')
    $deadline = (Get-Date).AddMinutes(5)
    while ((Get-Date) -lt $deadline) {
        $desktop = (& ssh @sshOptions $target '(Get-Process explorer -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -ne 0 } | Measure-Object).Count' 2>$null) -join ''
        if ($desktop.Trim() -match '^[1-9]') { break }
        Start-Sleep -Seconds 10
    }
    if ((Get-Date) -ge $deadline) { throw 'no desktop session on the VM within 5 minutes of the restart' }
    Write-Step 'the desktop session is back'
    Start-Sleep -Seconds 20
}

function Invoke-State([string]$state) {
    [void](Invoke-Firewall 'alive')
    Write-Step "rig firewall, state $state"
    $command = "powershell -NoProfile -ExecutionPolicy Bypass -File $remote\tools\desktop-task.ps1 -Name $who -Script $remote\tests\rigs\firewall.ps1 -Out $remote\results\fw-$state -TimeoutSeconds $RigTimeoutSeconds -ScriptArguments '-State $state'"
    & ssh @sshOptions $target $command | Where-Object { $_ -match 'FAIL|RESULT|TIMEOUT|note:|finished|leftover' } | Out-Host
    $code = $LASTEXITCODE
    & scp @sshOptions -q -r "${target}:$remoteUnix/results/fw-$state" $results
    if ($code -ne 0) { $script:failed = $true; Write-Step "state $state failed ($code)" }
    [void](Invoke-Firewall 'alive')
}

try {
    if (Test-Path $results) { Remove-Item $results -Recurse -Force }
    New-Item -ItemType Directory -Force $results | Out-Null
    Enter-Lock 'win-build' 'firewall test (states changed, two restarts)'
    Enter-Lock 'win-desktop' 'firewall test (states changed, two restarts)'
    $built = (Get-Remote "(Test-Path $remote\build\package\foo_unison.fb2k-component) -and (Test-Path $remote\build\bin\x64\foo_unison_testdriver.dll) -and (Test-Path $remote\cache\foobar2000_v1.6.20.exe)") -join ''
    if ($built.Trim() -ne 'True') { throw "no build or installers in $remote; run tools\vm.ps1 -Build -Package and a scenario first" }
    foreach ($file in 'tools\firewall-remote.ps1', 'tools\firewall-guard.ps1', 'tools\desktop-task.ps1', 'tests\rigs\Rig.psm1', 'tests\rigs\firewall.ps1') {
        Send-File (Join-Path $root $file) "$remoteUnix/$($file.Replace('\', '/'))"
    }

    Write-Step 'firewall state before the test'
    $before = Invoke-Firewall 'report'
    Set-Content -Path (Join-Path $results 'before.txt') -Value $before -Encoding utf8
    Write-Step 'arming the guard that puts the services back if contact is lost for 15 minutes'
    [void](Invoke-Firewall 'arm')

    foreach ($state in $States) {
        switch ($state) {
            'off' { [void](Invoke-Firewall 'off') }
            'on-prompt' { [void](Invoke-Firewall 'on') }
            'on-allowed' {
                [void](Invoke-Firewall 'on')
                $programs = @(foreach ($version in '1.6.20', '2.26.3-x64', '2.26.3-x86') { foreach ($role in 'main', 'follower') { "$remote\rigs\fw-on-allowed-$version-$role\foobar2000.exe" } }) -join ';'
                [void](Invoke-Firewall 'allow' $programs)
            }
            'on-silent' { [void](Invoke-Firewall 'on-silent') }
            'service-disabled' {
                [void](Invoke-Firewall 'off')
                [void](Invoke-Firewall 'clear-rules')
                $script:servicesTouched = $true
                [void](Invoke-Firewall 'disable-service')
                Write-Step 'restarting the VM'
                & ssh @sshOptions $target "powershell -NoProfile -ExecutionPolicy Bypass -File $remote\tools\firewall-remote.ps1 -Action reboot" 2>$null | Out-Null
                Wait-Back
                [void](Invoke-Firewall 'report')
            }
            'bfe-stopped' {
                $script:servicesTouched = $true
                [void](Invoke-Firewall 'stop-bfe')
                [void](Invoke-Firewall 'report')
            }
            default { throw "unknown state $state" }
        }
        Invoke-State $state
        if ($state -like 'on*') { [void](Invoke-Firewall 'clear-rules') }
    }
} catch {
    $failed = $true
    Write-Host "FAILED: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace
} finally {
    try {
        Write-Step 'putting the firewall back as it was'
        if ($servicesTouched) {
            [void](Invoke-Firewall 'restore-services')
            Write-Step 'restarting the VM'
            & ssh @sshOptions $target "powershell -NoProfile -ExecutionPolicy Bypass -File $remote\tools\firewall-remote.ps1 -Action reboot" 2>$null | Out-Null
            Wait-Back
        }
        [void](Invoke-Firewall 'off')
        [void](Invoke-Firewall 'clear-rules')
        $after = Invoke-Firewall 'report'
        Set-Content -Path (Join-Path $results 'after.txt') -Value $after -Encoding utf8
        $same = (($before | Where-Object { $_ -notlike 'display *' }) -join "`n") -eq (($after | Where-Object { $_ -notlike 'display *' }) -join "`n")
        if ($same) { Write-Step 'the firewall state is back exactly as before' } else { $failed = $true; Write-Step 'THE FIREWALL STATE DIFFERS FROM BEFORE: compare before.txt and after.txt' }
        [void](Invoke-Firewall 'disarm')
    } catch {
        $failed = $true
        Write-Host "RESTORE FAILED: $($_.Exception.Message). The guard on the VM stays armed and puts the services back on its own if contact is lost."
    }
    Exit-Locks
}
if ($failed) { exit 1 }
exit 0

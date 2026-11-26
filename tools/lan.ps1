#requires -Version 5.1
param(
    [string]$Task = 'm0',
    [string]$MainHost = '192.168.1.93',
    [string]$FollowerHost = '192.168.1.90',
    [string]$Key = (Join-Path $env:USERPROFILE '.ssh\egm-vm-testing.key'),
    [string]$LockFolder = 'C:\work\LOCKS',
    [int]$WaitMinutes = 60,
    [int]$YieldSeconds = 90,
    [int]$TimeoutSeconds = 1200
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$root = Split-Path -Parent $PSScriptRoot
$who = "foo_unison-$Task"
$near = "C:\work\$who"
$nearUnix = "C:/work/$who"
$far = 'C:\work\foo_unison-lan'
$farUnix = 'C:/work/foo_unison-lan'
$results = Join-Path $root 'build\vm\lan'
$main = "jon@$MainHost"
$follower = "jon@$FollowerHost"
$sshOptions = @('-i', $Key, '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=15', '-o', 'LogLevel=ERROR')
$busyPrograms = @('foobar2000', 'Arena', 'Avenue', 'Resolume', 'RobotStudio', 'Liberation')
$held = @()
$failed = $false

function Write-Step($text) {
    Write-Host ("==== {0} {1}" -f (Get-Date -Format 'HH:mm:ss'), $text)
}

function Get-Remote($target, $command) {
    $output = & ssh @sshOptions $target $command
    if ($LASTEXITCODE -ne 0) { throw "remote command failed on $target ($LASTEXITCODE): $command" }
    return $output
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

function Get-YieldRest {
    $last = Get-ChildItem $LockFolder -Directory -Filter 'win-build.released-foo_unison-*' -ErrorAction SilentlyContinue | ForEach-Object {
        $when = [datetime]::MinValue
        if ([datetime]::TryParseExact($_.Name.Substring($_.Name.Length - 11), 'MMdd-HHmmss', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$when)) { $when }
    } | Sort-Object | Select-Object -Last 1
    if (-not $last) { return 0 }
    $rest = [int]($YieldSeconds - ((Get-Date) - $last).TotalSeconds)
    if ($rest -gt 0 -and $rest -le $YieldSeconds) { return $rest }
    return 0
}

function Copy-Between($from, $to) {
    & scp @sshOptions -q -3 "${main}:$from" "${follower}:$to"
    if ($LASTEXITCODE -ne 0) { throw "copying $from to the second PC failed" }
}

function Send-Text($target, $local, $remotePath) {
    & scp @sshOptions -q $local "${target}:$remotePath"
    if ($LASTEXITCODE -ne 0) { throw "sending $local failed" }
}

try {
    $running = @((Get-Remote $follower '(Get-Process | Where-Object { $_.SessionId -ne 0 } | Select-Object -ExpandProperty Name | Sort-Object -Unique) -join '';''') -join '' -split ';')
    $busy = @($running | Where-Object { $name = $_; @($busyPrograms | Where-Object { $name -like "$_*" }).Count -gt 0 })
    if ($busy.Count -gt 0) { throw "the second PC is in use ($($busy -join ', ') running); nothing was started there" }
    Write-Step "the second PC runs none of: $($busyPrograms -join ', ')"
    $built = (Get-Remote $main "(Test-Path $near\build\bin\x64\unison_client.exe) -and (Test-Path $near\build\bin\Win32\foo_unison.dll) -and (Test-Path $near\cache\foobar2000_v1.6.20.exe)") -join ''
    if ($built.Trim() -ne 'True') { throw "no build in $near on the main PC; run tools\vm.ps1 -Build and a scenario first" }

    $deadline = (Get-Date).AddMinutes($WaitMinutes)
    $told = $false
    for (;;) {
        $rest = Get-YieldRest
        if ($rest -gt 0) {
            Write-Step "leaving the VM to others for $rest s after this project's last turn"
            Start-Sleep -Seconds $rest
        }
        try {
            Enter-Lock 'win-build' 'two-machine test, main PC side'
            Enter-Lock 'win-desktop' 'two-machine test, main PC side'
            break
        } catch {
            foreach ($name in $held) { Remove-Item (Join-Path $LockFolder $name) -Recurse -Force }
            $held = @()
            if ((Get-Date) -ge $deadline) { throw }
            if (-not $told) { Write-Step "waiting up to $WaitMinutes min: $($_.Exception.Message)"; $told = $true }
            Start-Sleep -Seconds 20
        }
    }

    Write-Step 'preparing both PCs'
    [void](Get-Remote $follower "if (Test-Path $far) { Remove-Item $far -Recurse -Force }; foreach (`$folder in 'tests\rigs', 'tools', 'build\bin\Win32', 'build\bin\x64', 'cache') { New-Item -ItemType Directory -Force (Join-Path '$far' `$folder) | Out-Null }; Test-Path $far")
    foreach ($file in 'Rig.psm1', 'lan-main.ps1') { Send-Text $main (Join-Path $root "tests\rigs\$file") "$nearUnix/tests/rigs/$file" }
    foreach ($file in 'Rig.psm1', 'lan-follower.ps1') { Send-Text $follower (Join-Path $root "tests\rigs\$file") "$farUnix/tests/rigs/$file" }
    Send-Text $follower (Join-Path $root 'tools\desktop-task.ps1') "$farUnix/tools/desktop-task.ps1"
    foreach ($file in 'build/bin/Win32/foo_unison.dll', 'build/bin/Win32/foo_unison_testdriver.dll', 'build/bin/x64/foo_unison.dll', 'build/bin/x64/foo_unison_testdriver.dll', 'build/bin/x64/unison_client.exe', 'cache/foobar2000_v1.6.20.exe', 'cache/foobar2000-x64_v2.26.3.exe') {
        Copy-Between "$nearUnix/$file" "$farUnix/$file"
    }
    $same = (Get-Remote $follower "(Get-FileHash $far\build\bin\x64\foo_unison.dll).Hash") -join ''
    $source = (Get-Remote $main "(Get-FileHash $near\build\bin\x64\foo_unison.dll).Hash") -join ''
    if ($same.Trim() -ne $source.Trim()) { throw 'the component on the second PC is not the one that was built' }

    if (Test-Path $results) { Remove-Item $results -Recurse -Force }
    New-Item -ItemType Directory -Force $results | Out-Null
    $mainCommand = "powershell -NoProfile -ExecutionPolicy Bypass -File $near\tools\desktop-task.ps1 -Name foo_unison-lan-main -Script $near\tests\rigs\lan-main.ps1 -Out $near\results\lan-main -TimeoutSeconds $TimeoutSeconds"
    $followerCommand = "powershell -NoProfile -ExecutionPolicy Bypass -File $far\tools\desktop-task.ps1 -Name foo_unison-lan -Script $far\tests\rigs\lan-follower.ps1 -Out $far\results\lan-follower -TimeoutSeconds $TimeoutSeconds -ScriptArguments '-MainAddress $MainHost'"
    Write-Step 'starting the main PC on the VM'
    $mainJob = Start-Job -ScriptBlock {
        param($options, $target, $command)
        & ssh @options $target $command
        "EXIT $LASTEXITCODE"
    } -ArgumentList $sshOptions, $main, $mainCommand
    Start-Sleep -Seconds 45
    Write-Step 'starting two followers on the second PC'
    & ssh @sshOptions $follower $followerCommand | Where-Object { $_ -match 'FAIL|RESULT|TIMEOUT|note:|finished|leftover' } | Out-Host
    if ($LASTEXITCODE -ne 0) { $failed = $true; Write-Step "the follower side failed ($LASTEXITCODE)" }
    Write-Step 'waiting for the main PC side'
    $mainOutput = @($mainJob | Wait-Job -Timeout ($TimeoutSeconds + 180) | Receive-Job)
    $mainOutput | Where-Object { $_ -match 'FAIL|RESULT|TIMEOUT|note:|finished|leftover|EXIT' } | Out-Host
    if (@($mainOutput | Where-Object { $_ -eq 'EXIT 0' }).Count -ne 1) { $failed = $true; Write-Step 'the main PC side failed' }
    Remove-Job $mainJob -Force -ErrorAction SilentlyContinue

    & scp @sshOptions -q -r "${main}:$nearUnix/results/lan-main" $results
    & scp @sshOptions -q -r "${follower}:$farUnix/results/lan-follower" $results
    Write-Step "results in $results"
} catch {
    $failed = $true
    Write-Host "FAILED: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace
} finally {
    try {
        $left = (Get-Remote $follower "Unregister-ScheduledTask -TaskName foo_unison-lan -Confirm:`$false -ErrorAction SilentlyContinue; Get-Process foobar2000 -ErrorAction SilentlyContinue | Where-Object { `$_.Path -and `$_.Path.StartsWith('$far') } | Stop-Process -Force; Start-Sleep -Seconds 1; if (Test-Path $far) { Remove-Item $far -Recurse -Force }; 'folder left: ' + (Test-Path $far) + '; task left: ' + [bool](Get-ScheduledTask -TaskName foo_unison-lan -ErrorAction SilentlyContinue)") -join ' '
        Write-Step "second PC cleaned up ($left)"
        if ($left -match 'True') { $failed = $true }
    } catch {
        $failed = $true
        Write-Host "CLEANUP OF THE SECOND PC FAILED: $($_.Exception.Message)"
    }
    Exit-Locks
}
if ($failed) { exit 1 }
exit 0

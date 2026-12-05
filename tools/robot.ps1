#requires -Version 5.1
param(
    [string]$Task = 'fix',
    [string]$VmHost = '192.168.1.93',
    [string]$RobotHost = '192.168.1.90',
    [string]$Key = (Join-Path $env:USERPROFILE '.ssh\egm-vm-testing.key'),
    [string]$LockFolder = 'C:\work\LOCKS',
    [int]$WaitMinutes = 60,
    [int]$TimeoutSeconds = 1500,
    [switch]$AllowRunningFoobar
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$root = Split-Path -Parent $PSScriptRoot
$who = "foo_unison-$Task"
$near = "C:\work\$who"
$nearUnix = "C:/work/$who"
$far = 'C:\work\foo_unison-robot'
$farUnix = 'C:/work/foo_unison-robot'
$results = Join-Path $root 'build\vm\robot'
$vm = "jon@$VmHost"
$robot = "jon@$RobotHost"
$sshOptions = @('-i', $Key, '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=15', '-o', 'LogLevel=ERROR')
$busyPrograms = @('Arena', 'Avenue', 'Resolume', 'RobotStudio', 'Liberation')
$quietMinutes = 10
$held = @()
$failed = $false
$backedUp = $false
$wasRunning = $false
$putBack = $false
$versionHeader = Get-Content (Join-Path $root 'src\host\version.h') -Raw
$version = (@('MAJOR', 'MINOR', 'PATCH') | ForEach-Object {
    if ($versionHeader -notmatch "#define UNISON_VERSION_$_ (\d+)") { throw "UNISON_VERSION_$_ not found" }
    $Matches[1]
}) -join '.'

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

function Send-Text($target, $local, $remotePath) {
    & scp @sshOptions -q $local "${target}:$remotePath"
    if ($LASTEXITCODE -ne 0) { throw "sending $local failed" }
}

function Copy-FromVm($from, $to) {
    & scp @sshOptions -q -3 "${vm}:$from" "${robot}:$to"
    if ($LASTEXITCODE -ne 0) { throw "copying $from to robot-pc failed" }
}

function Invoke-ConsoleTask($name, $script) {
    $file = Join-Path $env:TEMP "$name.ps1"
    [IO.File]::WriteAllText($file, $script, (New-Object Text.UTF8Encoding $false))
    Send-Text $robot $file "$farUnix/$name.ps1"
    Remove-Item $file -Force
    $command = "`$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File $far\$name.ps1'; " +
        "`$principal = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Limited; " +
        "Register-ScheduledTask -TaskName foo_unison-$name -Action `$action -Principal `$principal -Force | Out-Null; Start-ScheduledTask -TaskName foo_unison-$name; " +
        "`$deadline = (Get-Date).AddSeconds(60); while ((Get-ScheduledTask -TaskName foo_unison-$name).State -eq 'Running' -and (Get-Date) -lt `$deadline) { Start-Sleep -Milliseconds 500 }; " +
        "Unregister-ScheduledTask -TaskName foo_unison-$name -Confirm:`$false; if (Test-Path $far\$name.txt) { Get-Content $far\$name.txt }"
    return Get-Remote $robot $command
}

function Get-ProfileState([string]$base = '') {
    $folder = if ($base) { "'$base'" } else { "(Join-Path `$env:APPDATA 'foobar2000')" }
    return Get-Remote $robot "`$base = $folder; Get-ChildItem `$base -Recurse -File -Force | Sort-Object FullName | ForEach-Object { `$_.FullName.Substring(`$base.Length) + ' ' + `$_.Length + ' ' + (Get-FileHash -LiteralPath `$_.FullName -Algorithm SHA256).Hash }"
}

function Invoke-Robot($script, $arguments) {
    $command = "powershell -NoProfile -ExecutionPolicy Bypass -File $far\tools\desktop-task.ps1 -Name foo_unison-robot -Script $far\tests\rigs\$script -Out $far\results\$($script -replace '\.ps1$', '') -TimeoutSeconds $TimeoutSeconds -ScriptArguments '$arguments'"
    & ssh @sshOptions $robot $command | Where-Object { $_ -match 'FAIL|RESULT|TIMEOUT|note:|finished|leftover' } | Out-Host
    return $LASTEXITCODE
}

function Start-Vm($phase, $extra) {
    $command = "powershell -NoProfile -ExecutionPolicy Bypass -File $near\tools\desktop-task.ps1 -Name foo_unison-robot-vm -Script $near\tests\rigs\robot-vm.ps1 -Out $near\results\robot-vm-$phase -TimeoutSeconds $TimeoutSeconds -ScriptArguments '-Phase $phase -RobotAddress $RobotHost$extra'"
    return Start-Job -ScriptBlock {
        param($options, $target, $command)
        & ssh @options $target $command
        "EXIT $LASTEXITCODE"
    } -ArgumentList $sshOptions, $vm, $command
}

function Wait-Vm($job) {
    $output = @($job | Wait-Job -Timeout ($TimeoutSeconds + 180) | Receive-Job)
    $output | Where-Object { $_ -match 'FAIL|RESULT|TIMEOUT|note:|finished|leftover|EXIT' } | Out-Host
    Remove-Job $job -Force -ErrorAction SilentlyContinue
    return (@($output | Where-Object { $_ -eq 'EXIT 0' }).Count -eq 1)
}

$closeScript = @'
$result = 'none'
$process = Get-Process foobar2000 -ErrorAction SilentlyContinue | Where-Object { $_.Path -like '*Program Files*foobar2000*' } | Select-Object -First 1
if ($process) {
    [void]$process.CloseMainWindow()
    if ($process.WaitForExit(30000)) { $result = "closed after a request, exit code $($process.ExitCode)" } else { $result = 'still running after 30 s' }
}
Set-Content -Path 'C:\work\foo_unison-robot\close.txt' -Value $result
'@

$idleScript = @'
$code = '[StructLayout(LayoutKind.Sequential)] struct Info { public uint Size; public uint Time; } [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref Info info); public static long Seconds() { var info = new Info(); info.Size = 8; if (!GetLastInputInfo(ref info)) return -1; return (long)(unchecked((uint)Environment.TickCount - info.Time) / 1000); }'
Add-Type -MemberDefinition $code -Name IdleProbe -Namespace UnisonRobot
Set-Content -Path 'C:\work\foo_unison-robot\idle.txt' -Value ([UnisonRobot.IdleProbe]::Seconds())
'@

$startScript = @'
Start-Process 'C:\Program Files (x86)\foobar2000\foobar2000.exe' -WorkingDirectory 'C:\Program Files (x86)\foobar2000'
Start-Sleep -Seconds 5
$running = [bool](Get-Process foobar2000 -ErrorAction SilentlyContinue)
Set-Content -Path 'C:\work\foo_unison-robot\start.txt' -Value "running: $running"
'@

try {
    $running = @((Get-Remote $robot '(Get-Process | Where-Object { $_.SessionId -ne 0 } | Select-Object -ExpandProperty Name | Sort-Object -Unique) -join '';''') -join '' -split ';')
    $busy = @($running | Where-Object { $name = $_; @($busyPrograms | Where-Object { $name -like "$_*" }).Count -gt 0 })
    if ($busy.Count -gt 0) { throw "robot-pc is in use ($($busy -join ', ') running); nothing was changed there" }
    $playing = (Get-Remote $robot '$a = (Get-Process RAATServer -ErrorAction SilentlyContinue | Measure-Object CPU -Sum).Sum; Start-Sleep -Seconds 5; $b = (Get-Process RAATServer -ErrorAction SilentlyContinue | Measure-Object CPU -Sum).Sum; [math]::Round([double]$b - [double]$a, 2)') -join ''
    if ([double]$playing -gt 0.5) { throw "Roon is playing on robot-pc (its audio engine used $playing s of processor time in 5 s); nothing was changed there" }
    [void](Get-Remote $robot "if (Test-Path $far) { throw 'a folder $far is already there' }; foreach (`$folder in 'tests\rigs', 'tools', 'bin', 'results') { New-Item -ItemType Directory -Force (Join-Path '$far' `$folder) | Out-Null }; 'ok'")
    $idle = [long]((Invoke-ConsoleTask 'idle' $idleScript) -join '')
    if ($idle -lt 0 -or $idle -lt $quietMinutes * 60) { throw "robot-pc was used $idle s ago (keyboard or mouse); nothing was changed there" }
    Write-Step ("robot-pc: no keyboard or mouse input for {0:N1} hours, Roon not playing" -f ($idle / 3600))
    $wasRunning = $running -contains 'foobar2000'
    Write-Step "robot-pc runs none of: $($busyPrograms -join ', '); its foobar2000 is $(if ($wasRunning) { 'running' } else { 'not running' })"
    if ($wasRunning -and -not $AllowRunningFoobar) { throw 'robot-pc''s foobar2000 is running; pass -AllowRunningFoobar to close it for the test (Jon''s word needed)' }
    $built = (Get-Remote $vm "(Test-Path $near\build\package\foo_unison.fb2k-component) -and (Test-Path $near\build\bin\x64\unison_client.exe) -and (Test-Path $near\build\bin\Win32\foo_unison_testdriver.dll)") -join ''
    if ($built.Trim() -ne 'True') { throw "no packaged build in $near on the VM; run tools\vm.ps1 -Task $Task -Build -Package with a scenario first" }

    $deadline = (Get-Date).AddMinutes($WaitMinutes)
    for (;;) {
        try {
            Enter-Lock 'win-build' 'robot-pc production test, VM side'
            Enter-Lock 'win-desktop' 'robot-pc production test, VM side'
            break
        } catch {
            foreach ($name in $held) { Remove-Item (Join-Path $LockFolder $name) -Recurse -Force }
            $held = @()
            if ((Get-Date) -ge $deadline) { throw }
            Start-Sleep -Seconds 20
        }
    }

    Write-Step 'preparing robot-pc'
    foreach ($file in 'Rig.psm1', 'robot-leader.ps1', 'robot-follower.ps1') { Send-Text $robot (Join-Path $root "tests\rigs\$file") "$farUnix/tests/rigs/$file" }
    Send-Text $robot (Join-Path $root 'tools\desktop-task.ps1') "$farUnix/tools/desktop-task.ps1"
    foreach ($file in 'Rig.psm1', 'robot-vm.ps1') { Send-Text $vm (Join-Path $root "tests\rigs\$file") "$nearUnix/tests/rigs/$file" }
    Copy-FromVm "$nearUnix/build/package/foo_unison.fb2k-component" "$farUnix/bin/foo_unison.fb2k-component"
    Copy-FromVm "$nearUnix/build/bin/Win32/foo_unison_testdriver.dll" "$farUnix/bin/foo_unison_testdriver.dll"
    $sent = (Get-Remote $robot "(Get-FileHash $far\bin\foo_unison.fb2k-component).Hash") -join ''
    $source = (Get-Remote $vm "(Get-FileHash $near\build\package\foo_unison.fb2k-component).Hash") -join ''
    if ($sent.Trim() -ne $source.Trim()) { throw 'the package on robot-pc is not the one that was built' }
    Write-Step "package $($source.Trim().Substring(0, 12)) on robot-pc"

    $idle = [long]((Invoke-ConsoleTask 'idle' $idleScript) -join '')
    if ($idle -lt 0 -or $idle -lt $quietMinutes * 60) { throw "robot-pc was used $idle s ago (keyboard or mouse) while the VM was awaited; nothing was changed there" }
    $playing = (Get-Remote $robot '$a = (Get-Process RAATServer -ErrorAction SilentlyContinue | Measure-Object CPU -Sum).Sum; Start-Sleep -Seconds 5; $b = (Get-Process RAATServer -ErrorAction SilentlyContinue | Measure-Object CPU -Sum).Sum; [math]::Round([double]$b - [double]$a, 2)') -join ''
    if ([double]$playing -gt 0.5) { throw 'Roon started playing on robot-pc while the VM was awaited; nothing was changed there' }
    $runningNow = @((Get-Remote $robot '(Get-Process | Where-Object { $_.SessionId -ne 0 } | Select-Object -ExpandProperty Name | Sort-Object -Unique) -join '';''') -join '' -split ';') -contains 'foobar2000'
    if ($runningNow -ne $wasRunning) { throw "robot-pc's foobar2000 was running: $wasRunning before the wait and is running: $runningNow now; nothing was changed there" }
    if ($wasRunning) {
        Write-Step 'closing robot-pc''s foobar2000 through its main window'
        $closed = (Invoke-ConsoleTask 'close' $closeScript) -join ' '
        Write-Step "robot-pc's foobar2000: $closed"
        if ($closed -notlike 'closed*') { throw "robot-pc's foobar2000 did not close: $closed" }
    }
    Write-Step 'copying robot-pc''s foobar2000 profile aside'
    $before = @(Get-ProfileState)
    [IO.File]::WriteAllLines((Join-Path $env:TEMP 'robot-profile-before.txt'), [string[]]$before)
    $listing = Join-Path $env:TEMP 'robot-profile-before-listing.txt'
    [IO.File]::WriteAllLines($listing, [string[]]$before, (New-Object Text.UTF8Encoding $false))
    Send-Text $robot $listing "$farUnix/profile-before.txt"
    Remove-Item $listing -Force
    [void](Get-Remote $robot "robocopy (Join-Path `$env:APPDATA 'foobar2000') $far\profile-before /MIR /COPY:DAT /DCOPY:DAT /R:1 /W:1 /NFL /NDL /NJH /NJS | Out-Null; if (`$LASTEXITCODE -ge 8) { throw 'robocopy failed' }; 'ok'")
    $backedUp = $true
    $copyState = @(Get-ProfileState "$far\profile-before")
    $copyDifference = @(Compare-Object $before $copyState -CaseSensitive)
    if ($copyDifference.Count -gt 0) { throw "the copy of robot-pc's profile differs from the profile in $($copyDifference.Count) lines, so nothing is installed; the copy stays in $far\profile-before" }
    $copied = @(Get-Remote $robot "Get-ChildItem $far\profile-before -Recurse -File -Force | Measure-Object -Property Length -Sum | ForEach-Object { [string]`$_.Count + ' files, ' + [string]`$_.Sum + ' bytes' }")
    Write-Step "profile copied: $($copied -join ' '); $($before.Count) files listed with their SHA-256"

    if (Test-Path $results) { Remove-Item $results -Recurse -Force }
    New-Item -ItemType Directory -Force $results | Out-Null

    Write-Step 'phase 1: robot-pc as Leader, three followers on the VM'
    $job = Start-Vm 'leader' ''
    Start-Sleep -Seconds 20
    $code = Invoke-Robot 'robot-leader.ps1' "-Package $far\bin\foo_unison.fb2k-component -Driver $far\bin\foo_unison_testdriver.dll -Version $version"
    if ($code -ne 0) { $failed = $true; Write-Step "the leader side on robot-pc failed ($code)" }
    if (-not (Wait-Vm $job)) { $failed = $true; Write-Step 'the follower side on the VM failed' }

    $names = @(Get-Remote $robot "if (Test-Path $far\results\robot-leader\leader-names.txt) { Get-Content $far\results\robot-leader\leader-names.txt -Encoding UTF8 }")
    $usable = @($names | Where-Object { $_ -and $_ -notmatch '^(Selection|Library Viewer Selection|Default)$' -and $_ -notlike 'Unison *' })
    $clash = if ($usable.Count -gt 0) { $usable[0] } else { '' }
    if ($clash -and $clash -notmatch '^(Selection|Library Viewer Selection)$') {
        Write-Step "phase 2: robot-pc as Follower of a leader on the VM (same-named playlist: '$clash')"
        $clashFile = Join-Path $env:TEMP 'robot-clash.txt'
        [IO.File]::WriteAllLines($clashFile, [string[]]@($clash), (New-Object Text.UTF8Encoding $false))
        Send-Text $robot $clashFile "$farUnix/clash.txt"
        Send-Text $vm $clashFile "$nearUnix/clash.txt"
        Remove-Item $clashFile -Force
        $job = Start-Vm 'follower' " -ClashFile $near\clash.txt"
        Start-Sleep -Seconds 40
        $code = Invoke-Robot 'robot-follower.ps1' "-LeaderAddress ${VmHost}:47816 -ClashFile $far\clash.txt"
        if ($code -ne 0) { $failed = $true; Write-Step "the follower side on robot-pc failed ($code)" }
        if (-not (Wait-Vm $job)) { $failed = $true; Write-Step 'the leader side on the VM failed' }
    } else {
        $failed = $true
        Write-Step "phase 2 skipped: no usable playlist name for the same-name case ('$clash')"
    }
    & scp @sshOptions -q -r "${robot}:$farUnix/results" $results
    & scp @sshOptions -q -r "${vm}:$nearUnix/results/robot-vm-leader" $results
    & scp @sshOptions -q -r "${vm}:$nearUnix/results/robot-vm-follower" $results
    Write-Step "results in $results"
} catch {
    $failed = $true
    Write-Host "FAILED: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace
} finally {
    try {
        [void](Get-Remote $robot "Unregister-ScheduledTask -TaskName foo_unison-* -Confirm:`$false -ErrorAction SilentlyContinue; exit 0")
    } catch {
        $failed = $true
        Write-Host "removing the scheduled tasks on robot-pc failed: $($_.Exception.Message)"
    }
    if ($backedUp) {
        try {
            $left = @(Get-Remote $robot "`$found = @(Get-Process foobar2000 -ErrorAction SilentlyContinue); foreach (`$process in `$found) { `$process.Path }; `$found | Stop-Process -Force -ErrorAction SilentlyContinue; if (`$found.Count -gt 0) { Start-Sleep -Seconds 2 }; exit 0")
            if ($left.Count -gt 0) { Write-Step "foobar2000 was still running on robot-pc ($($left -join ', ')): ended before the profile is put back" }
        } catch {
            $failed = $true
            Write-Host "ending a leftover foobar2000 on robot-pc failed: $($_.Exception.Message)"
        }
        try {
            Write-Step 'putting robot-pc''s profile back'
            [void](Get-Remote $robot "robocopy $far\profile-before (Join-Path `$env:APPDATA 'foobar2000') /MIR /COPY:DAT /DCOPY:DAT /R:1 /W:1 /NFL /NDL /NJH /NJS | Out-Null; if (`$LASTEXITCODE -ge 8) { throw 'robocopy failed' }; 'ok'")
            $after = @(Get-ProfileState)
            $beforeList = [IO.File]::ReadAllLines((Join-Path $env:TEMP 'robot-profile-before.txt'))
            $difference = @(Compare-Object $beforeList $after -CaseSensitive)
            if ($difference.Count -eq 0) {
                $putBack = $true
                Write-Step "robot-pc's profile is back exactly as before ($($after.Count) files, every SHA-256 the same)"
                [void](Get-Remote $robot "Remove-Item $far\profile-before -Recurse -Force; 'ok'")
            } else {
                $failed = $true
                Write-Step "ROBOT-PC'S PROFILE DIFFERS FROM BEFORE in $($difference.Count) lines; the copy stays in $far\profile-before"
                $difference | Select-Object -First 20 | ForEach-Object { Write-Host "    $($_.SideIndicator) $($_.InputObject)" }
            }
            Remove-Item (Join-Path $env:TEMP 'robot-profile-before.txt') -Force -ErrorAction SilentlyContinue
        } catch {
            $failed = $true
            Write-Host "PUTTING ROBOT-PC BACK FAILED: $($_.Exception.Message); the copy stays in $far\profile-before"
        }
    }
    if ($wasRunning -and $backedUp -and -not $putBack) {
        Write-Host "robot-pc's foobar2000 is left closed because its profile was not put back exactly; the copy is in $far\profile-before"
    } elseif ($wasRunning) {
        try {
            $started = (Invoke-ConsoleTask 'start' $startScript) -join ' '
            Write-Step "robot-pc's foobar2000 started again: $started"
        } catch {
            $failed = $true
            Write-Host "STARTING ROBOT-PC'S FOOBAR2000 AGAIN FAILED: $($_.Exception.Message)"
        }
    }
    try {
        $left = (Get-Remote $robot "if (Test-Path $far\profile-before) { 'profile copy kept' } else { if (Test-Path $far) { Remove-Item $far -Recurse -Force }; 'folder left: ' + (Test-Path $far) }") -join ' '
        Write-Step "robot-pc cleaned up ($left)"
    } catch {
        $failed = $true
        Write-Host "cleaning up robot-pc failed: $($_.Exception.Message)"
    }
    Exit-Locks
}
if ($failed) { exit 1 }
exit 0

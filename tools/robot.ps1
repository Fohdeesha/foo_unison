#requires -Version 5.1
param(
    [string]$Task = 'fix',
    [string]$VmHost = '192.168.1.93',
    [string]$RobotHost = '192.168.1.90',
    [string]$Key = (Join-Path $env:USERPROFILE '.ssh\egm-vm-testing.key'),
    [string]$LockFolder = 'C:\work\LOCKS',
    [int]$WaitMinutes = 60,
    [int]$TimeoutSeconds = 1500,
    [string]$Tree = 'working',
    [switch]$AllowRunningFoobar,
    [switch]$UseProductionPc
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

if (-not $UseProductionPc) {
    Write-Host 'robot.ps1 is locked. It installs a test build into robot-pc''s own foobar2000 and changes its role, and that foobar2000 is a production follower since 2026-12-06. It needs Jon''s word; with it, pass -UseProductionPc. Nothing was contacted.'
    exit 1
}
Import-Module (Join-Path $PSScriptRoot 'common.psm1') -Force

$root = Split-Path -Parent $PSScriptRoot
$who = "foo_unison-$Task"
$near = "C:\work\$who"
$nearUnix = "C:/work/$who"
$far = 'C:\work\foo_unison-robot'
$farUnix = 'C:/work/foo_unison-robot'
$copy = "$far\profile-before"
$listing = Join-Path $env:TEMP 'robot-profile-before.txt'
$results = Join-Path $root 'build\vm\robot'
$vm = "jon@$VmHost"
$robot = "jon@$RobotHost"
$busyPrograms = @('Arena', 'Avenue', 'Resolume', 'RobotStudio', 'Liberation')
$farTasks = @('foo_unison-robot', 'foo_unison-robot-idle', 'foo_unison-robot-close', 'foo_unison-robot-start')
$show = 'FAIL|RESULT|TIMEOUT|note:|finished|leftover'
$quietMinutes = 10
$failed = $false
$made = $false
$closed = $false
$backedUp = $false
$putBack = $false
Initialize-Tools $who $Key $LockFolder
$versionHeader = Get-Content (Join-Path $root 'src\host\version.h') -Raw
$version = (@('MAJOR', 'MINOR', 'PATCH') | ForEach-Object {
    if ($versionHeader -notmatch "#define UNISON_VERSION_$_ (\d+)") { throw "UNISON_VERSION_$_ not found" }
    $Matches[1]
}) -join '.'

function Invoke-ConsoleTask($name, $script) {
    $file = Join-Path (Get-Stage) "$name.ps1"
    [IO.File]::WriteAllText($file, $script, (New-Object Text.UTF8Encoding $false))
    Send-File $robot $file "$farUnix/$name.ps1"
    $command = "`$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File $far\$name.ps1'; " +
        "`$principal = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Limited; " +
        "Register-ScheduledTask -TaskName foo_unison-robot-$name -Action `$action -Principal `$principal -Force | Out-Null; Start-ScheduledTask -TaskName foo_unison-robot-$name; " +
        (Get-TaskWait "foo_unison-robot-$name" 60) +
        "Unregister-ScheduledTask -TaskName foo_unison-robot-$name -Confirm:`$false; if (Test-Path $far\$name.txt) { Get-Content $far\$name.txt }"
    return Get-Remote $robot $command
}

function Get-ProfileState([string]$base = '') {
    $folder = if ($base) { "'$base'" } else { "(Join-Path `$env:APPDATA 'foobar2000')" }
    return Get-Remote $robot "`$base = $folder; Get-ChildItem `$base -Recurse -File -Force | Sort-Object FullName | ForEach-Object { `$_.FullName.Substring(`$base.Length) + ' ' + `$_.Length + ' ' + (Get-FileHash -LiteralPath `$_.FullName -Algorithm SHA256).Hash }"
}

function Invoke-Robot($script, $arguments) {
    return Invoke-Remote $robot "powershell -NoProfile -ExecutionPolicy Bypass -File $far\tools\desktop-task.ps1 -Name foo_unison-robot -Script $far\tests\rigs\$script -Out $far\results\$($script -replace '\.ps1$', '') -TimeoutSeconds $TimeoutSeconds -ScriptArguments '$arguments'" $show
}

function Start-Vm($phase, $extra) {
    return Start-Remote $vm "powershell -NoProfile -ExecutionPolicy Bypass -File $near\tools\desktop-task.ps1 -Name foo_unison-robot-vm -Script $near\tests\rigs\robot-vm.ps1 -Out $near\results\robot-vm-$phase -TimeoutSeconds $TimeoutSeconds -ScriptArguments '-Phase $phase -RobotAddress $RobotHost$extra'"
}

function Assert-Build {
    $manifest = @(Get-Remote $vm "if ((Test-Path $near\build\package\foo_unison.fb2k-component) -and (Test-Path $near\build\bin\x64\unison_client.exe) -and (Test-Path $near\build\bin\Win32\foo_unison_testdriver.dll)) { Get-Content $near\build\package\manifest.txt }")
    if ($manifest.Count -eq 0) { throw "no packaged build in $near on the VM; run tools\vm.ps1 -Task $Task -Build -Package with a scenario first" }
    $built = @($manifest | Where-Object { $_ -match '^tree ' }) -join ' '
    if ($built -ne "tree $treeId") { throw "the package in $near was built from '$built' and not from tree $treeId ($Tree); build it again, or name its tree with -Tree" }
}

function Assert-NotBusy {
    $busy = @(Get-RunningPrograms $robot $busyPrograms)
    if ($busy.Count -gt 0) { throw "robot-pc is in use ($($busy -join ', ') running); nothing was changed there" }
    $playing = (Get-Remote $robot '$a = (Get-Process RAATServer -ErrorAction SilentlyContinue | Measure-Object CPU -Sum).Sum; Start-Sleep -Seconds 5; $b = (Get-Process RAATServer -ErrorAction SilentlyContinue | Measure-Object CPU -Sum).Sum; [math]::Round([double]$b - [double]$a, 2)') -join ''
    if ([double]$playing -gt 0.5) { throw "Roon is playing on robot-pc (its audio engine used $playing s of processor time in 5 s); nothing was changed there" }
    Write-Step "robot-pc runs none of: $($busyPrograms -join ', '); Roon is not playing"
}

function Assert-NoInput {
    $idle = [long]((Invoke-ConsoleTask 'idle' $idleScript) -join '')
    if ($idle -lt $quietMinutes * 60) { throw "robot-pc was used $idle s ago (keyboard or mouse); nothing was changed there" }
    Write-Step ("robot-pc: no keyboard or mouse input for {0:N1} hours" -f ($idle / 3600))
}

$closeScript = @'
$result = 'none'
$process = Get-Process foobar2000 -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq 'C:\Program Files (x86)\foobar2000\foobar2000.exe' } | Select-Object -First 1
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
    $treeId = Get-TreeId $Tree
    Assert-Build
    Assert-NotBusy
    New-RemoteFolder $robot $far @('tests\rigs', 'tools', 'bin', 'results')
    $made = $true
    Assert-NoInput
    $wasRunning = @(Get-RunningPrograms $robot 'foobar2000').Count -gt 0
    Write-Step "robot-pc's foobar2000 is $(if ($wasRunning) { 'running' } else { 'not running' })"
    if ($wasRunning -and -not $AllowRunningFoobar) { throw 'robot-pc''s foobar2000 is running; pass -AllowRunningFoobar to close it for the test (Jon''s word needed)' }
    Enter-Locks @('win-build', 'win-desktop') 'robot-pc production test, VM side' $WaitMinutes
    Assert-Build

    Write-Step 'preparing robot-pc'
    foreach ($file in 'Rig.psm1', 'robot-leader.ps1', 'robot-follower.ps1') { Send-File $robot (Join-Path $root "tests\rigs\$file") "$farUnix/tests/rigs/$file" }
    Send-File $robot (Join-Path $root 'tools\desktop-task.ps1') "$farUnix/tools/desktop-task.ps1"
    foreach ($file in 'Rig.psm1', 'robot-vm.ps1') { Send-File $vm (Join-Path $root "tests\rigs\$file") "$nearUnix/tests/rigs/$file" }
    Copy-Remote $vm "$nearUnix/build/package/foo_unison.fb2k-component" $robot "$farUnix/bin/foo_unison.fb2k-component"
    Copy-Remote $vm "$nearUnix/build/bin/Win32/foo_unison_testdriver.dll" $robot "$farUnix/bin/foo_unison_testdriver.dll"
    $sent = (Get-Remote $robot "(Get-FileHash $far\bin\foo_unison.fb2k-component).Hash") -join ''
    $source = (Get-Remote $vm "(Get-FileHash $near\build\package\foo_unison.fb2k-component).Hash") -join ''
    if ($sent.Trim() -ne $source.Trim()) { throw 'the package on robot-pc is not the one that was built' }
    Write-Step "package $($source.Trim().Substring(0, 12)) of tree $treeId on robot-pc"

    Assert-NotBusy
    Assert-NoInput
    if ((@(Get-RunningPrograms $robot 'foobar2000').Count -gt 0) -ne $wasRunning) { throw 'robot-pc''s foobar2000 was started or closed while the VM was awaited; nothing was changed there' }
    if ($wasRunning) {
        Write-Step 'closing robot-pc''s foobar2000 through its main window'
        $answer = (Invoke-ConsoleTask 'close' $closeScript) -join ' '
        $closed = $answer -like 'closed*'
        Write-Step "robot-pc's foobar2000: $answer"
        if (-not $closed) { throw "robot-pc's foobar2000 did not close: $answer" }
        if (@(Get-RunningPrograms $robot 'foobar2000').Count -gt 0) { throw 'another foobar2000 is still running on robot-pc; nothing was changed there' }
    }
    Write-Step 'copying robot-pc''s foobar2000 profile aside'
    $before = @(Get-ProfileState)
    [void](Get-Remote $robot "robocopy (Join-Path `$env:APPDATA 'foobar2000') $copy /MIR /COPY:DAT /DCOPY:DAT /R:1 /W:1 /NFL /NDL /NJH /NJS | Out-Null; if (`$LASTEXITCODE -ge 8) { throw 'robocopy failed' }; 'ok'")
    $difference = @(Compare-Object $before @(Get-ProfileState $copy) -CaseSensitive)
    if ($difference.Count -gt 0) { throw "the copy of robot-pc's profile differs from the profile in $($difference.Count) lines, so nothing is installed and the profile is left alone" }
    [IO.File]::WriteAllLines($listing, [string[]]$before, (New-Object Text.UTF8Encoding $false))
    Send-File $robot $listing "$farUnix/profile-before.txt"
    $backedUp = $true
    Write-Step "profile copied; $($before.Count) files, every SHA-256 the same"

    if (Test-Path $results) { Remove-Item $results -Recurse -Force }
    New-Item -ItemType Directory -Force $results | Out-Null

    Write-Step 'phase 1: robot-pc as Leader, three followers on the VM'
    $job = Start-Vm 'leader' ''
    Start-Sleep -Seconds 20
    $code = Invoke-Robot 'robot-leader.ps1' "-Package $far\bin\foo_unison.fb2k-component -Driver $far\bin\foo_unison_testdriver.dll -Version $version"
    if ($code -ne 0) { $failed = $true; Write-Step "the leader side on robot-pc failed ($code)" }
    if ((Wait-Remote $job ($TimeoutSeconds + 180) $show) -ne 0) { $failed = $true; Write-Step 'the follower side on the VM failed' }

    $names = @(Get-Remote $robot "if (Test-Path $far\results\robot-leader\leader-names.txt) { Get-Content $far\results\robot-leader\leader-names.txt -Encoding UTF8 }")
    $usable = @($names | Where-Object { $_ -and $_ -notmatch '^(Selection|Library Viewer Selection|Default)$' -and $_ -notlike 'Unison *' })
    $clash = if ($usable.Count -gt 0) { $usable[0] } else { '' }
    if ($clash -and $clash -notmatch '^(Selection|Library Viewer Selection)$') {
        Write-Step "phase 2: robot-pc as Follower of a leader on the VM (same-named playlist: '$clash')"
        $clashFile = Join-Path (Get-Stage) 'clash.txt'
        [IO.File]::WriteAllLines($clashFile, [string[]]@($clash), (New-Object Text.UTF8Encoding $false))
        Send-File $robot $clashFile "$farUnix/clash.txt"
        Send-File $vm $clashFile "$nearUnix/clash.txt"
        $job = Start-Vm 'follower' " -ClashFile $near\clash.txt"
        Start-Sleep -Seconds 40
        $code = Invoke-Robot 'robot-follower.ps1' "-LeaderAddress ${VmHost}:47816 -ClashFile $far\clash.txt"
        if ($code -ne 0) { $failed = $true; Write-Step "the follower side on robot-pc failed ($code)" }
        if ((Wait-Remote $job ($TimeoutSeconds + 180) $show) -ne 0) { $failed = $true; Write-Step 'the leader side on the VM failed' }
    } else {
        $failed = $true
        Write-Step "phase 2 skipped: no usable playlist name for the same-name case ('$clash')"
    }
    [void](Receive-File $robot "$farUnix/results" $results)
    foreach ($phase in 'leader', 'follower') { [void](Receive-File $vm "$nearUnix/results/robot-vm-$phase" $results) }
    Write-Step "results in $results"
} catch {
    $failed = $true
    Write-Host "FAILED: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace
} finally {
    if ($backedUp) {
        try {
            Remove-RemoteTask $robot $farTasks
            Write-Step 'putting robot-pc''s profile back'
            $answer = @(Get-Remote $robot "`$running = @(Get-Process foobar2000 -ErrorAction SilentlyContinue); if (`$running.Count -gt 0) { foreach (`$process in `$running) { 'running: process ' + `$process.Id + ' ' + `$process.Path } } else { robocopy $copy (Join-Path `$env:APPDATA 'foobar2000') /MIR /COPY:DAT /DCOPY:DAT /R:1 /W:1 /NFL /NDL /NJH /NJS | Out-Null; if (`$LASTEXITCODE -ge 8) { throw 'robocopy failed' }; 'ok' }")
            if ($answer[0] -ne 'ok') { throw "a foobar2000 is running there ($($answer -join ', ')), and this script ends none: nothing was written under it" }
            $difference = @(Compare-Object $before @(Get-ProfileState) -CaseSensitive)
            $difference | Select-Object -First 20 | ForEach-Object { Write-Host "    $($_.SideIndicator) $($_.InputObject)" }
            if ($difference.Count -gt 0) { throw "it differs from before in $($difference.Count) lines" }
            $putBack = $true
            Write-Step "robot-pc's profile is back exactly as before ($($before.Count) files, every SHA-256 the same)"
            Remove-Item $listing -Force
        } catch {
            $failed = $true
            Write-Host "ROBOT-PC'S PROFILE WAS NOT PUT BACK: $($_.Exception.Message)"
            Write-Host 'Do it by hand on robot-pc:'
            Write-Host '  1. close foobar2000'
            Write-Host "  2. robocopy $copy `$env:APPDATA\foobar2000 /MIR /COPY:DAT /DCOPY:DAT"
            Write-Host "  3. compare the files with $far\profile-before.txt (path, size, SHA-256; the same list is $listing on this PC)"
            Write-Host "  4. start foobar2000 again if it was running before (it was: $wasRunning)"
            Write-Host "  5. delete $far"
        }
    }
    if ($closed -and ($putBack -or -not $backedUp)) {
        try {
            $started = (Invoke-ConsoleTask 'start' $startScript) -join ' '
            Write-Step "robot-pc's foobar2000 started again: $started"
        } catch {
            $failed = $true
            Write-Host "STARTING ROBOT-PC'S FOOBAR2000 AGAIN FAILED: $($_.Exception.Message)"
        }
    }
    if ($made -and ($putBack -or -not $backedUp)) {
        try {
            Remove-RemoteFolder $robot $far $farTasks
        } catch {
            $failed = $true
            Write-Host "CLEANING UP ROBOT-PC FAILED: $($_.Exception.Message)"
        }
    }
    Exit-Locks
    Remove-Stage
}
if ($failed) { exit 1 }
exit 0

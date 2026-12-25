#requires -Version 5.1
param(
    [string]$Only = '',
    [int]$ToolTimeoutSeconds = 300
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$standIn = Join-Path $PSScriptRoot 'stand-in'
$scratch = Join-Path $root 'build\tool-tests'
$world = Join-Path $scratch 'world'
$repo = Join-Path $scratch 'repo'
$locks = Join-Path $world 'LOCKS'
$vm = Join-Path $world 'pcs\vm.test'
$robot = Join-Path $world 'pcs\robot.test'
$mine = 'C:\work\foo_unison-tooltest'
$fast = '-Key none -YieldSeconds 0 -WaitMinutes 0 -LockFolder ' + $locks
$vmTool = "$fast -VmHost vm.test -Task tooltest"
$lanTool = "$fast -MainHost vm.test -FollowerHost robot.test -Task fix"
$robotTool = "-Key none -WaitMinutes 0 -LockFolder $locks -VmHost vm.test -RobotHost robot.test -Task fix -Tree HEAD -UseProductionPc"
$firewallTool = "-Key none -LockFolder $locks -VmHost vm.test -Task fix"
$robotProfile = "$robot\appdata\foobar2000"

function Set-Text($path, $text) {
    New-Item -ItemType Directory -Force (Split-Path -Parent $path) | Out-Null
    [IO.File]::WriteAllText($path, $text)
}

function New-Pc($folder) {
    New-Item -ItemType Directory -Force "$folder\work", "$folder\tasks" | Out-Null
    Set-Text "$folder\processes.txt" "10|explorer|1|C:\Windows\explorer.exe`r`n"
    Set-Text "$folder\rules.txt" ''
    foreach ($pair in 'free=200', 'idle=99999', 'task-state=3', 'start-BFE=2', 'start-mpssvc=3', 'loaded-BFE=2', 'loaded-mpssvc=3', 'status-BFE=Running', 'status-mpssvc=Running', 'profile-Domain=True False', 'profile-Private=False True', 'profile-Public=True True') {
        $name, $value = $pair -split '='
        Set-Text "$folder\state\$name" $value
    }
    Set-Text "$folder\appdata\foobar2000\playlists-v1.4\index.dat" 'the real list'
    Set-Text "$folder\appdata\foobar2000\Core.cfg" 'settings'
}

function New-World {
    if (Test-Path $world) { Remove-Item $world -Recurse -Force }
    New-Item -ItemType Directory -Force $locks | Out-Null
    New-Pc $vm
    New-Pc $robot
    $tree = "$vm\work\foo_unison-fix"
    foreach ($file in 'build\package\foo_unison.fb2k-component', 'build\bin\Win32\foo_unison.dll', 'build\bin\Win32\foo_unison_testdriver.dll', 'build\bin\x64\foo_unison.dll', 'build\bin\x64\foo_unison_testdriver.dll', 'build\bin\x64\unison_client.exe', 'cache\foobar2000_v1.6.20.exe', 'cache\foobar2000-x64_v2.26.3.exe', 'tests\rigs\none', 'tools\none') { Set-Text "$tree\$file" $file }
    Set-Text "$tree\build\package\manifest.txt" "foo_unison 1.2.3`r`ntree $treeId`r`n"
    $env:UNISON_NOW = ''
    $env:UNISON_DESKTOP = ''
}

function Invoke-Tool($tool, $arguments) {
    $call = Join-Path $world 'call.ps1'
    Set-Text $call ". '$standIn\near.ps1'`n& '$repo\$tool' $arguments`nexit `$LASTEXITCODE`n"
    $process = Start-Process powershell.exe -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $call -RedirectStandardOutput "$world\out.txt" -RedirectStandardError "$world\err.txt" -WindowStyle Hidden -PassThru
    $null = $process.Handle
    if (-not $process.WaitForExit($ToolTimeoutSeconds * 1000)) {
        & taskkill.exe /T /F /PID $process.Id | Out-Null
        [void]$process.WaitForExit(30000)
        throw "$tool did not end within $ToolTimeoutSeconds s"
    }
    $process.WaitForExit()
    return [pscustomobject]@{ Code = $process.ExitCode; Text = [IO.File]::ReadAllText("$world\out.txt") + [IO.File]::ReadAllText("$world\err.txt") }
}

function Invoke-Far($pc, $command) {
    $env:PATH = "$standIn;$env:PATH"
    try { & "$standIn\ssh.ps1" "jon@$pc" $command } finally { $env:PATH = $env:PATH.Substring($standIn.Length + 1) }
}

function Expect($condition, $text) {
    if (-not $condition) { $script:missed += $text }
}

function Get-Log {
    if (Test-Path "$world\log.txt") { return @([IO.File]::ReadAllLines("$world\log.txt")) }
    return @()
}

function Get-FirewallState {
    return (@('start-BFE', 'start-mpssvc', 'profile-Domain', 'profile-Private', 'profile-Public') | ForEach-Object { "$_=" + [IO.File]::ReadAllText("$vm\state\$_") }) -join ', '
}

function Get-ProfileText {
    return (Get-ChildItem $robotProfile -Recurse -File | Sort-Object FullName | ForEach-Object { $_.FullName.Substring($robotProfile.Length) + '=' + [IO.File]::ReadAllText($_.FullName) }) -join ', '
}

function Add-Process($pc, $line) { Add-Content "$pc\processes.txt" $line }
function Set-Lock($name, $file, $text) { Set-Text "$locks\$name\$file" $text }
function Set-WaitForAlive($pc) {
    Set-Text "$pc\on-task.ps1" @'
$count = {
    $reader = New-Object IO.StreamReader([IO.File]::Open("$env:UNISON_WORLD\log.txt", 'Open', 'Read', 'ReadWrite'))
    try { [regex]::Matches($reader.ReadToEnd(), '-Action alive').Count } finally { $reader.Dispose() }
}
$first = & $count
$watch = [Diagnostics.Stopwatch]::StartNew()
while ($watch.Elapsed.TotalSeconds -lt 25) {
    if ((& $count) -ge $first + 2) { $global:LASTEXITCODE = 0; return }
    [Threading.Thread]::Sleep(300)
}
'RESULT FAIL: no sign of life while it waited'
$global:LASTEXITCODE = 1
'@
}

$oldStage = @{ file = 'tools\vm.ps1'; find = "    Remove-Stage`n"; replace = "    if (Test-Path `"C:\work\`$who`") { Remove-Item `"C:\work\`$who`" -Recurse -Force }`n" }
$oldRobotEnd = @{ file = 'tools\robot.ps1'; find = 'if ($made -and ($putBack -or -not $backedUp)) {'; replace = 'if ($putBack -or -not $backedUp) {' }

$checks = @(
    @{
        name = 'F96 vm.ps1 -Clean leaves a folder of the same name on this PC alone'
        old = $oldStage
        run = {
            New-Item -ItemType Directory "$vm\work\foo_unison-tooltest" | Out-Null
            Set-Text "$mine\profile.txt" 'kept'
            $result = Invoke-Tool 'tools\vm.ps1' "$vmTool -Clean"
            Expect ($result.Code -eq 0) "exit $($result.Code)"
            Expect (-not (Test-Path "$vm\work\foo_unison-tooltest")) 'the folder on the VM is gone'
            Expect (Test-Path "$mine\profile.txt") 'the folder on this PC survives'
        }
    },
    @{
        name = 'F96 a run that stops early (disk full) leaves it alone'
        old = $oldStage
        run = {
            Set-Text "$vm\state\free" '10'
            Set-Text "$mine\profile.txt" 'kept'
            $result = Invoke-Tool 'tools\vm.ps1' "$vmTool -Build"
            Expect ($result.Code -eq 1 -and $result.Text -like '*under 60 GB free*') 'the run stops for the full disk'
            Expect (Test-Path "$mine\profile.txt") 'the folder on this PC survives'
        }
    },
    @{
        name = 'F96 a run that finds the VM taken leaves it alone'
        old = $oldStage
        run = {
            Set-Lock 'win-build' 'holder.txt' 'someone else'
            Set-Text "$mine\profile.txt" 'kept'
            $result = Invoke-Tool 'tools\vm.ps1' "$vmTool -Build"
            Expect ($result.Code -eq 1 -and $result.Text -like '*lock win-build is held*') 'the run stops for the lock'
            Expect (Test-Path "$mine\profile.txt") 'the folder on this PC survives'
        }
    },
    @{
        name = 'F96 a normal run leaves it alone and keeps no staging folder'
        old = $oldStage
        run = {
            Set-Text "$mine\profile.txt" 'kept'
            $before = @(Get-ChildItem 'C:\work' -Directory -Filter 'foo_unison-stage-*' | ForEach-Object { $_.FullName })
            $result = Invoke-Tool 'tools\vm.ps1' "$vmTool -Tree HEAD -Build -Package -Clean"
            Expect ($result.Code -eq 0) "exit $($result.Code)"
            Expect ((Get-Content "$repo\build\vm\tooltest\tree-id.txt") -eq $treeId) 'the results came back with the tree id'
            Expect (Test-Path "$mine\profile.txt") 'the folder on this PC survives'
            $left = @(Get-ChildItem 'C:\work' -Directory -Filter 'foo_unison-stage-*' | Where-Object { $before -notcontains $_.FullName })
            Expect ($left.Count -eq 0) 'no staging folder is left'
            $left | Remove-Item -Recurse -Force
        }
    },
    @{
        name = 'vm.ps1 -Script with -Clean runs the script'
        old = @{ file = 'tools\vm.ps1'; find = '-not ($Build -or $Script -or $Rig.Count -gt 0)'; replace = '-not ($Build -or $Rig.Count -gt 0)' }
        run = {
            $result = Invoke-Tool 'tools\vm.ps1' "$vmTool -Tree HEAD -Script 'tests\some.ps1' -Clean"
            Expect ($result.Code -eq 0) "exit $($result.Code)"
            Expect ((Test-Path "$vm\ran.txt") -and (Get-Content "$vm\ran.txt") -contains 'some.ps1') 'the script ran'
        }
    },
    @{
        name = 'F114 vm.ps1 -Desktop takes both locks, sends the installers and tells the script'
        old = @{ file = 'tools\vm.ps1'; find = '$needsDesktop = $Desktop -or $Rig.Count -gt 0'; replace = '$needsDesktop = $Rig.Count -gt 0' }
        run = {
            $result = Invoke-Tool 'tools\vm.ps1' "$vmTool -Tree HEAD -Desktop -Script 'tests\some.ps1'"
            Expect ($result.Code -eq 0) "exit $($result.Code)"
            Expect ((Test-Path "$vm\ran.txt") -and (Get-Content "$vm\ran.txt") -contains 'some.ps1 on the desktop') 'the script was told that it has the desktop'
            Expect (Test-Path "$vm\work\foo_unison-tooltest\cache\foobar2000_v1.exe") 'the installers are on the VM'
            Expect (Test-Path "$vm\work\foo_unison-tooltest\cache\components\fb1.6\one.dll") 'the component sets are on the VM'
            Expect (@(Get-ChildItem $locks -Filter 'win-desktop.released-*').Count -eq 1) 'the desktop lock was taken and released'
        }
    },
    @{
        name = 'F108 -Clean removes nothing while win-build is held'
        old = @{ file = 'tools\vm.ps1'; find = "    Enter-Locks `$locks 'build and tests' `$WaitMinutes"; replace = "    if (-not `$onlyClean) { Enter-Locks `$locks 'build and tests' `$WaitMinutes }" }
        run = {
            Set-Lock 'win-build' 'holder.txt' 'another run of this task'
            Set-Text "$vm\work\foo_unison-tooltest\tree.txt" 'in use'
            Set-Text "$vm\tasks\foo_unison-tooltest" 'in use'
            $result = Invoke-Tool 'tools\vm.ps1' "$vmTool -Clean"
            Expect ($result.Code -eq 1) "exit $($result.Code)"
            Expect (Test-Path "$vm\work\foo_unison-tooltest\tree.txt") 'the tree of the other run is still there'
            Expect (Test-Path "$vm\tasks\foo_unison-tooltest") 'its task is still there'
        }
    },
    @{
        name = 'F108 -Clean removes nothing while win-desktop is held, and keeps no lock'
        old = @{ file = 'tools\vm.ps1'; find = 'if ($Clean -or $needsDesktop)'; replace = 'if ($needsDesktop)' }
        run = {
            Set-Lock 'win-desktop' 'holder.txt' 'another run of this task'
            Set-Text "$vm\work\foo_unison-tooltest\tree.txt" 'in use'
            $result = Invoke-Tool 'tools\vm.ps1' "$vmTool -Clean"
            Expect ($result.Code -eq 1) "exit $($result.Code)"
            Expect (Test-Path "$vm\work\foo_unison-tooltest\tree.txt") 'the tree of the other run is still there'
            Expect ((@(Get-ChildItem $locks | ForEach-Object { $_.Name }) -join ',') -eq 'win-desktop') 'only the lock of the other run is left'
        }
    },
    @{
        name = 'F111 F108 the waiting line names a holder kept in a file called holder, and -Clean goes on when the lock is free'
        old = @{ file = 'tools\common.psm1'; find = 'Get-ChildItem $path -File -Force'; replace = "Get-ChildItem `$path -File -Force -Filter 'holder.txt'" }
        run = {
            Set-Lock 'win-build' 'holder' "`r`n   `r`nother project, until noon`r`n"
            New-Item -ItemType Directory "$vm\work\foo_unison-tooltest" | Out-Null
            Set-Text "$world\on-sleep.ps1" "Remove-Item '$locks\win-build' -Recurse -Force -ErrorAction SilentlyContinue"
            $result = Invoke-Tool 'tools\vm.ps1' ("$vmTool -Clean" -replace '-WaitMinutes 0', '-WaitMinutes 5')
            Expect ($result.Code -eq 0) "exit $($result.Code)"
            Expect ($result.Text -like '*waiting up to 5 min: lock win-build is held: other project, until noon*') 'the waiting line names the holder'
            Expect (-not (Test-Path "$vm\work\foo_unison-tooltest")) 'the folder is removed once the lock is free'
        }
    },
    @{
        name = 'a lock folder that cannot be made is not taken for a held lock'
        old = @{ file = 'tools\common.psm1'; find = '    New-Item -ItemType Directory -Force $script:locks | Out-Null'; replace = '' }
        run = {
            $result = Invoke-Tool 'tools\vm.ps1' "$vmTool -Clean -LockFolder '$world\no:folder'".Replace("-LockFolder $locks ", '')
            Expect ($result.Code -eq 1 -and $result.Text -notlike '*is held*') "exit $($result.Code) without a word about a holder"
        }
    },
    @{
        name = 'F111 a long holder line is cut to 200 characters'
        old = @{ file = 'tools\common.psm1'; find = '[Math]::Min(200, $line.Trim().Length)'; replace = '$line.Trim().Length' }
        run = {
            Set-Lock 'win-build' 'holder' ('x' * 500)
            $result = Invoke-Tool 'tools\vm.ps1' "$vmTool -Clean"
            Expect ($result.Text -match 'is held: (x+)' -and $Matches[1].Length -eq 200) 'the line has 200 characters'
        }
    },
    @{
        name = 'F111 a lock folder without a file says so'
        old = @{ file = 'tools\common.psm1'; find = "return 'there is no file in it that says by whom'"; replace = "return ''" }
        run = {
            New-Item -ItemType Directory "$locks\win-build" | Out-Null
            $result = Invoke-Tool 'tools\vm.ps1' "$vmTool -Clean"
            Expect ($result.Text -like '*lock win-build is held: there is no file in it*') 'the line says that there is no file'
        }
    },
    @{
        name = 'F109 a lock released on 31 December counts in January, and tomorrow''s date is last year''s'
        old = @{ file = 'tools\common.psm1'; find = 'if ($when -gt $now) { $when.AddYears(-1) } else { $when }'; replace = '$when' }
        run = {
            $env:UNISON_NOW = '2027-01-01 00:00:20'
            foreach ($when in '1231-235940', '1130-101010', '0615-101010') { New-Item -ItemType Directory "$locks\win-build.released-foo_unison-x-$when" | Out-Null }
            New-Item -ItemType Directory "$vm\work\foo_unison-tooltest" | Out-Null
            $result = Invoke-Tool 'tools\vm.ps1' ("$vmTool -Clean" -replace '-YieldSeconds 0', '-YieldSeconds 90')
            Expect ($result.Code -eq 0) "exit $($result.Code)"
            Expect ($result.Text -match 'leaving the VM to others for (\d+) s' -and [int]$Matches[1] -gt 20 -and [int]$Matches[1] -le 50) 'it waits for the rest of the 90 seconds'
            Expect (@(Get-ChildItem $locks -Filter 'win-build.released-foo_unison-tooltest-0101-*').Count -eq 1) 'the released lock keeps the name format'
        }
    },
    @{
        name = 'F109 a lock of last December alone is old in January'
        old = @{ file = 'tools\common.psm1'; find = 'if ($when -gt $now) { $when.AddYears(-1) } else { $when }'; replace = '$when' }
        run = {
            $env:UNISON_NOW = '2027-01-05 12:00:00'
            New-Item -ItemType Directory "$locks\win-build.released-foo_unison-x-1220-101010" | Out-Null
            $result = Invoke-Tool 'tools\vm.ps1' ("$vmTool -Clean" -replace '-YieldSeconds 0', '-YieldSeconds 90')
            Expect ($result.Text -notmatch 'leaving the VM to others') 'there is nothing to wait for'
        }
    },
    @{
        name = 'F112 -Clean ends the test installs of its own folder only'
        old = @{ file = 'tools\common.psm1'; find = "StartsWith('`$folder\'"; replace = "StartsWith('`$folder'" }
        run = {
            Set-Text "$vm\work\foo_unison-tooltest\rigs\a\foobar2000.exe" ''
            Add-Process $vm "21|foobar2000|1|$vm\work\foo_unison-tooltest\rigs\a\foobar2000.exe"
            Add-Process $vm "22|foobar2000|1|$vm\work\foo_unison-tooltest0\rigs\a\foobar2000.exe"
            $result = Invoke-Tool 'tools\vm.ps1' "$vmTool -Clean"
            $left = [IO.File]::ReadAllText("$vm\processes.txt")
            Expect ($result.Code -eq 0) "exit $($result.Code)"
            Expect ($left -notmatch '21\|') 'the one in its folder is ended'
            Expect ($left -match '22\|') 'the one in a folder that only begins the same lives on'
        }
    },
    @{
        name = 'F112 desktop-task.ps1 ends the leftovers of its own tree only'
        old = @{ file = 'tools\desktop-task.ps1'; find = 'StartsWith("$root\"'; replace = 'StartsWith($root' }
        run = {
            $tree = "$vm\work\foo_unison-m1"
            Set-Text "$tree\tools\desktop-task.ps1" ([IO.File]::ReadAllText("$repo\tools\desktop-task.ps1"))
            Set-Text "$tree\rig.ps1" 'param($Out)'
            Add-Process $vm "31|foobar2000|1|$vm\work\foo_unison-m1\rigs\a\foobar2000.exe"
            Add-Process $vm "32|foobar2000|1|$vm\work\foo_unison-m10\rigs\a\foobar2000.exe"
            $text = (Invoke-Far 'vm.test' '& C:\work\foo_unison-m1\tools\desktop-task.ps1 -Name foo_unison-m1 -Script C:\work\foo_unison-m1\rig.ps1 -Out C:\work\foo_unison-m1\results\rig; exit $LASTEXITCODE') -join "`n"
            $left = [IO.File]::ReadAllText("$vm\processes.txt")
            Expect ($text -like '*RESULT PASS*' -and $LASTEXITCODE -eq 4) "the rig ran and the leftover was reported ($LASTEXITCODE)"
            Expect ($left -notmatch '31\|') 'the leftover of its tree is ended'
            Expect ($left -match '32\|') 'the one of another tree lives on'
        }
    },
    @{
        name = 'desktop-task.ps1 notices a script that ended without a result'
        old = @{ file = 'tools\desktop-task.ps1'; find = '$task.State -ne $running'; replace = '$task.State -eq $running' }
        run = {
            Set-Text "$vm\work\foo_unison-m1\tools\desktop-task.ps1" ([IO.File]::ReadAllText("$repo\tools\desktop-task.ps1"))
            Set-Text "$vm\work\foo_unison-m1\rig.ps1" 'param($Out)'
            Set-Text "$vm\no-result" ''
            Set-Text "$vm\on-sleep.ps1" 'Microsoft.PowerShell.Utility\Start-Sleep -Milliseconds 300'
            $text = (Invoke-Far 'vm.test' '& C:\work\foo_unison-m1\tools\desktop-task.ps1 -Name foo_unison-m1 -Script C:\work\foo_unison-m1\rig.ps1 -Out C:\work\foo_unison-m1\results\rig -TimeoutSeconds 20; exit $LASTEXITCODE') -join "`n"
            Expect ($text -like '*the script ended without a result (task result 1)*' -and $LASTEXITCODE -eq 3) "it is said with exit 3 ($LASTEXITCODE)"
            Expect (-not (Test-Path "$vm\tasks\foo_unison-m1")) 'the task is removed'
        }
    },
    @{
        name = 'F104 firewall.ps1 without the lock touches nothing'
        old = @{ file = 'tools\firewall.ps1'; find = "    if (`$armed) {"; replace = "    if (`$true) {" }
        run = {
            Set-OtherGuard
            Set-Lock 'win-build' 'holder.txt' 'another run'
            $before = Get-FirewallState
            $result = Invoke-Tool 'tools\firewall.ps1' $firewallTool
            Expect ($result.Code -eq 1 -and $result.Text -like '*lock win-build is held*') 'the run is refused'
            Expect ((Get-FirewallState) -eq $before) "the firewall stays as the other run set it: $(Get-FirewallState)"
            Expect (Test-Path "$vm\work\foo_unison-fw\state.json") 'the guard of the other run stays armed'
            Expect ([IO.File]::ReadAllText("$vm\rules.txt") -like '*other.exe*') 'its rule stays'
        }
    },
    @{
        name = 'F104 lan.ps1 -Firewall without the lock touches nothing'
        old = @{ file = 'tools\lan.ps1'; find = "    if (`$armed) {`n        try {"; replace = "    if (`$true) {`n        try {" }
        run = {
            Set-OtherGuard
            Set-Lock 'win-build' 'holder.txt' 'another run'
            $before = Get-FirewallState
            $result = Invoke-Tool 'tools\lan.ps1' "$lanTool -Firewall blocked"
            Expect ($result.Code -eq 1 -and $result.Text -like '*lock win-build is held*') 'the run is refused'
            Expect ((Get-FirewallState) -eq $before) "the firewall stays as the other run set it: $(Get-FirewallState)"
            Expect (Test-Path "$vm\work\foo_unison-fw\state.json") 'the guard of the other run stays armed'
        }
    },
    @{
        name = 'F104 F105 a guard that is armed already is neither replaced nor disarmed'
        old = @{ file = 'tools\firewall-remote.ps1'; find = 'New-Item -ItemType Directory $folder | Out-Null } catch {'; replace = 'New-Item -ItemType Directory -Force $folder | Out-Null } catch {' }
        run = {
            Set-OtherGuard
            $saved = [IO.File]::ReadAllText("$vm\work\foo_unison-fw\state.json")
            $before = Get-FirewallState
            $result = Invoke-Tool 'tools\firewall.ps1' $firewallTool
            Expect ($result.Code -eq 1) "exit $($result.Code)"
            Expect ((Test-Path "$vm\work\foo_unison-fw\state.json") -and [IO.File]::ReadAllText("$vm\work\foo_unison-fw\state.json") -eq $saved) 'the saved state is the one of the other run'
            Expect ((Get-FirewallState) -eq $before) "the firewall stays as the other run set it: $(Get-FirewallState)"
        }
    },
    @{
        name = 'F105 firewall.ps1 puts back profiles and start types as they were'
        old = @{ file = 'tools\firewall-remote.ps1'; find = '-Enabled $old.enabled -NotifyOnListen $old.notify'; replace = '-Enabled False -NotifyOnListen False' }
        run = {
            $before = Get-FirewallState
            $result = Invoke-Tool 'tools\firewall.ps1' $firewallTool
            Expect ($result.Code -eq 0) "exit $($result.Code)"
            Expect ((Get-FirewallState) -eq $before) "before: $before; after: $(Get-FirewallState)"
            Expect (-not (Test-Path "$vm\work\foo_unison-fw") -and -not (Test-Path "$vm\tasks\foo_unison-fw-guard")) 'the guard is gone'
            Expect (@(Get-Log | Where-Object { $_ -like '*-Action disable-service*' -or $_ -like '*-Action stop-bfe*' }).Count -eq 2) 'the services were touched in between'
        }
    },
    @{
        name = 'F105 the start types go back to what they were'
        old = @{ file = 'tools\firewall-remote.ps1'; find = '-Name Start -Value $service.start'; replace = '-Name Start -Value 2' }
        run = {
            $before = Get-FirewallState
            $result = Invoke-Tool 'tools\firewall.ps1' "$firewallTool -States service-disabled"
            Expect ($result.Code -eq 0) "exit $($result.Code)"
            Expect ((Get-FirewallState) -eq $before) "before: $before; after: $(Get-FirewallState)"
        }
    },
    @{
        name = 'F105 lan.ps1 -Firewall puts the firewall back as it was'
        old = @{ file = 'tools\firewall-remote.ps1'; find = '-Enabled $old.enabled -NotifyOnListen $old.notify'; replace = '-Enabled False -NotifyOnListen False' }
        run = {
            $before = Get-FirewallState
            $result = Invoke-Tool 'tools\lan.ps1' "$lanTool -Firewall allowed"
            Expect ($result.Code -eq 0) "exit $($result.Code)"
            Expect ((Get-FirewallState) -eq $before) "before: $before; after: $(Get-FirewallState)"
            Expect ([IO.File]::ReadAllText("$vm\rules.txt").Trim() -eq '') 'the rule for the test install is gone'
        }
    },
    @{
        name = 'F105 the guard puts back the saved state when contact is lost, with a disabled service too'
        old = @{ file = 'tools\firewall-guard.ps1'; find = "& (Join-Path `$PSScriptRoot 'firewall-remote.ps1') -Action restore"; replace = "'nothing'" }
        run = {
            $before = Get-FirewallState
            Send-FirewallScripts
            foreach ($action in 'arm', 'on-silent', 'disable-service', 'reboot') { [void](Invoke-Far 'vm.test' "powershell -NoProfile -File C:\work\foo_unison-fix\tools\firewall-remote.ps1 -Action $action") }
            Expect ((Get-FirewallState) -ne $before) 'the test changed the firewall first'
            (Get-Item "$vm\work\foo_unison-fw\alive.txt").LastWriteTime = [datetime]::Now.AddMinutes(-20)
            Set-Text "$vm\on-sleep.ps1" "Add-Content '$vm\naps.txt' 'nap'; if (@(Get-Content '$vm\naps.txt').Count -ge 4) { Remove-Item '$vm\work\foo_unison-fw\state.json' }"
            [void](Invoke-Far 'vm.test' '& C:\work\foo_unison-fw\firewall-guard.ps1')
            Expect ((Get-FirewallState) -eq $before) "before: $before; after: $(Get-FirewallState)"
            Expect (@(Get-Content "$vm\restarts.txt").Count -eq 2) 'the guard restarted the VM once'
        }
    },
    @{
        name = 'F106 firewall.ps1 gives the sign of life while a rig runs'
        old = @{ file = 'tools\common.psm1'; find = "        try { & `$Alive | Out-Null } catch { Write-Step `"no sign of life given: `$(`$_.Exception.Message)`" }`n"; replace = '' }
        run = {
            Set-WaitForAlive $vm
            $result = Invoke-Tool 'tools\firewall.ps1' "$firewallTool -States on-prompt"
            Expect ($result.Code -eq 0) "exit $($result.Code)"
            Expect ($result.Text -notlike '*no sign of life*') 'the rig saw the sign of life twice'
        }
    },
    @{
        name = 'F106 lan.ps1 -Firewall gives the sign of life while it waits for either side'
        old = @{ file = 'tools\common.psm1'; find = "        try { & `$Alive | Out-Null } catch { Write-Step `"no sign of life given: `$(`$_.Exception.Message)`" }`n"; replace = '' }
        run = {
            Set-WaitForAlive $robot
            Set-WaitForAlive $vm
            $result = Invoke-Tool 'tools\lan.ps1' "$lanTool -Firewall blocked"
            Expect ($result.Code -eq 0) "exit $($result.Code)"
            Expect ($result.Text -notlike '*no sign of life*') 'both sides saw the sign of life twice'
        }
    },
    @{
        name = 'F107 a refused lan.ps1 leaves the run in progress alone'
        old = @{ file = 'tools\lan.ps1'; find = '    if ($made) {'; replace = '    if ($true) {' }
        run = {
            Set-OtherLan
            Add-Process $robot "41|foobar2000|1|$robot\work\foo_unison-lan\rigs\a\foobar2000.exe"
            $result = Invoke-Tool 'tools\lan.ps1' $lanTool
            Expect ($result.Code -eq 1 -and $result.Text -like '*the second PC is in use*') 'the run is refused'
            Expect ([IO.File]::ReadAllText("$robot\processes.txt") -match '41\|') 'its foobar2000 runs on'
            Expect (Test-Path "$robot\work\foo_unison-lan\rigs\a\foobar2000.exe") 'its folder is still there'
            Expect (Test-Path "$robot\tasks\foo_unison-lan") 'its task is still there'
        }
    },
    @{
        name = 'F107 a folder that is there already is a refusal'
        old = @{ file = 'tools\common.psm1'; find = '"cmd /c mkdir $folder; if'; replace = '"if (Test-Path $folder) { Remove-Item $folder -Recurse -Force }; cmd /c mkdir $folder; if' }
        run = {
            Set-OtherLan
            $result = Invoke-Tool 'tools\lan.ps1' $lanTool
            Expect ($result.Code -eq 1 -and $result.Text -like '*foo_unison-lan is already on*') 'the run is refused'
            Expect (Test-Path "$robot\work\foo_unison-lan\rigs\a\foobar2000.exe") 'the folder is still there'
            Expect (Test-Path "$robot\tasks\foo_unison-lan") 'the task is still there'
        }
    },
    @{
        name = 'F107 a lan.ps1 run cleans up what it made, in both directions'
        old = @{ file = 'tools\lan.ps1'; find = '    if ($made) {'; replace = '    if ($false) {' }
        run = {
            foreach ($direction in '', ' -Reverse') {
                $result = Invoke-Tool 'tools\lan.ps1' "$lanTool$direction"
                Expect ($result.Code -eq 0) "exit $($result.Code)$direction"
                Expect (-not (Test-Path "$robot\work\foo_unison-lan")) "the folder on the second PC is gone$direction"
            }
        }
    },
    @{
        name = 'F100 robot.ps1 refuses without -UseProductionPc before it contacts anything'
        old = @{ file = 'tools\robot.ps1'; find = 'if (-not $UseProductionPc) {'; replace = 'if ($false) {' }
        run = {
            $result = Invoke-Tool 'tools\robot.ps1' ($robotTool -replace ' -UseProductionPc', '')
            Expect ($result.Code -eq 1 -and $result.Text -like '*production follower since 2026-12-06*-UseProductionPc*') 'it refuses and says why'
            Expect (@(Get-Log).Count -eq 0) "nothing was contacted: $(@(Get-Log).Count) commands"
        }
    },
    @{
        name = 'F101 a refused robot.ps1 leaves the folder and the tasks of the other run alone'
        old = $oldRobotEnd
        run = {
            Set-Text "$robot\work\foo_unison-robot\profile-before\index.dat" 'the copy of the other run'
            foreach ($task in 'foo_unison-robot', 'foo_unison-lan') { Set-Text "$robot\tasks\$task" 'other' }
            $result = Invoke-Tool 'tools\robot.ps1' $robotTool
            Expect ($result.Code -eq 1 -and $result.Text -like '*foo_unison-robot is already on*') 'the run is refused'
            Expect (Test-Path "$robot\work\foo_unison-robot\profile-before\index.dat") 'the folder of the other run is still there'
            Expect ((Test-Path "$robot\tasks\foo_unison-robot") -and (Test-Path "$robot\tasks\foo_unison-lan")) 'the tasks are still there'
        }
    },
    @{
        name = 'F101 F103 a whole robot.ps1 run puts everything back and removes its own tasks only'
        old = @{ file = 'tools\robot.ps1'; find = "`$farTasks = @('foo_unison-robot',"; replace = "`$farTasks = @('foo_unison-*'," }
        run = {
            Set-Text "$robot\tasks\foo_unison-twopc-agent" 'other'
            Add-Process $robot '51|foobar2000|1|C:\Program Files (x86)\foobar2000\foobar2000.exe'
            $before = Get-ProfileText
            $result = Invoke-Tool 'tools\robot.ps1' "$robotTool -AllowRunningFoobar"
            Expect ($result.Code -eq 0) "exit $($result.Code)"
            Expect ($result.Text -like '*back exactly as before*started again: running: True*') 'the profile is back and foobar2000 runs again'
            Expect ((Get-ProfileText) -eq $before) "profile: $(Get-ProfileText)"
            Expect (-not (Test-Path "$robot\work\foo_unison-robot")) 'its folder is gone'
            Expect ((@(Get-ChildItem "$robot\tasks" | ForEach-Object { $_.Name }) -join ',') -eq 'foo_unison-twopc-agent') 'only the task of the two-PC test is left'
        }
    },
    @{
        name = 'F99 a copy that differs is never put back'
        old = @{ file = 'tools\robot.ps1'; find = '    $difference = @(Compare-Object $before @(Get-ProfileState $copy)'; replace = "    `$backedUp = `$true`n    `$difference = @(Compare-Object `$before @(Get-ProfileState `$copy)" }
        run = {
            Set-Text "$robot\spoil-copy" ''
            $before = Get-ProfileText
            $result = Invoke-Tool 'tools\robot.ps1' $robotTool
            Expect ($result.Code -eq 1 -and $result.Text -like '*profile differs from the profile*nothing is installed*') 'the run stops at the comparison'
            Expect ((Get-ProfileText) -eq $before) "profile: $(Get-ProfileText)"
        }
    },
    @{
        name = 'F102 a foobar2000 that somebody started is not ended, and nothing is written under it'
        old = @{ file = 'tools\robot.ps1'; find = '"`$running = @(Get-Process foobar2000'; replace = '"Get-Process foobar2000 | Stop-Process -Force; `$running = @(Get-Process foobar2000' }
        run = {
            Set-Text "$robot\on-task.ps1" "if ([IO.File]::ReadAllText('$robot\processes.txt') -notmatch '61\|') { Add-Content '$robot\processes.txt' '61|foobar2000|1|C:\Program Files (x86)\foobar2000\foobar2000.exe' }"
            $result = Invoke-Tool 'tools\robot.ps1' $robotTool
            Expect ($result.Code -eq 1) "exit $($result.Code)"
            Expect ([IO.File]::ReadAllText("$robot\processes.txt") -match '61\|') 'that foobar2000 runs on'
            Expect ((Get-ProfileText) -like '*changed by the test*') 'the profile was not written'
            Expect (Test-Path "$robot\work\foo_unison-robot\profile-before\Core.cfg") 'the copy stays'
            Expect ($result.Text -like '*WAS NOT PUT BACK*process 61*by hand*robocopy*') 'it says what to do by hand'
        }
    },
    @{
        name = 'F103 robot.ps1 refuses a package of another tree'
        old = @{ file = 'tools\robot.ps1'; find = 'if ($built -ne "tree $treeId")'; replace = 'if ($false)' }
        run = {
            foreach ($line in 'tree 0123456789012345678901234567890123456789', 'no tree at all') {
                Set-Text "$vm\work\foo_unison-fix\build\package\manifest.txt" "foo_unison 1.2.3`r`n$line`r`n"
                $result = Invoke-Tool 'tools\robot.ps1' $robotTool
                Expect ($result.Code -eq 1 -and $result.Text -like "*and not from tree $treeId*") "refused with '$line'"
            }
            Expect (@(Get-Log | Where-Object { $_ -like 'robot.test>*' }).Count -eq 0) 'robot-pc was not contacted'
        }
    },
    @{
        name = 'F123 mutations.ps1 fails when no case matches'
        old = @{ file = 'tests\mutations.ps1'; find = 'if ($unknown.Count -gt 0 -or $selected.Count -eq 0) {'; replace = 'if ($false) {' }
        run = {
            foreach ($arguments in '-Case no_such_case', '-Only host', '-Only net -Case engine_two', '-Case reactor_one+no_such_case') {
                $result = Invoke-Tool 'tests\mutations.ps1' $arguments
                Expect ($result.Code -eq 3 -and $result.Text -like '*NOT RUN: no case matches*') "$arguments gives exit $($result.Code)"
            }
        }
    },
    @{
        name = 'F114 a host case is caught only by a FAIL line of its rig that holds its text'
        old = @{ file = 'tests\mutations.ps1'; find = '$_.Contains($mutation.filter)'; replace = '$true' }
        run = {
            Set-HostCases
            $env:UNISON_DESKTOP = '1'
            $result = Invoke-Tool 'tests\mutations.ps1' '-Only host'
            Expect ($result.Code -eq 1) "exit $($result.Code)"
            Expect ($result.Text -like '*baseline ok*rig short*') 'the rig ran on the unchanged sources first'
            Expect ($result.Text -match 'CAUGHT +first ') 'the first case is caught'
            Expect ($result.Text -match 'NOT BY ITS TEST +second ') 'the second fails with another line'
            Expect ($result.Text -match 'MISSED +third ') 'the third is missed'
            Expect ($result.Text -match 'NOT RUN +fourth: a host case may change src/host only') 'a case outside src/host is refused'
            Expect ([IO.File]::ReadAllText("$repo\src\host\one.cpp") -eq 'guard') 'the source is as before'
        }
    },
    @{
        name = 'F114 a rig that fails on the unchanged sources proves nothing'
        old = @{ file = 'tests\mutations.ps1'; find = "    if (`$run.code -eq 0) {`n        Write-Host `"baseline ok    [rig"; replace = "    if (`$true) {`n        Write-Host `"baseline ok    [rig" }
        run = {
            Set-HostCases
            Set-Text "$repo\src\host\one.cpp" 'guard caught'
            $env:UNISON_DESKTOP = '1'
            $result = Invoke-Tool 'tests\mutations.ps1' '-Case short'
            Expect ($result.Code -eq 3 -and $result.Text -match 'BASELINE FAIL +first ') "exit $($result.Code)"
        }
    },
    @{
        name = 'F114 host cases run only when asked for'
        old = @{ file = 'tests\mutations.ps1'; find = "{ `$Case -or `$_.suite -ne 'host' }"; replace = '{ $true }' }
        run = {
            Set-HostCases
            $env:UNISON_DESKTOP = '1'
            $result = Invoke-Tool 'tests\mutations.ps1' ''
            Expect ($result.Code -eq 3 -and $result.Text -like '*no case matches*') "exit $($result.Code)"
        }
    },
    @{
        name = 'F114 host cases refuse to run without the desktop'
        old = @{ file = 'tests\mutations.ps1'; find = '-and -not $env:UNISON_DESKTOP'; replace = '-and $false' }
        run = {
            Set-HostCases
            $result = Invoke-Tool 'tests\mutations.ps1' '-Case short'
            Expect ($result.Code -eq 3 -and $result.Text -like '*vm.ps1 -Desktop*') "exit $($result.Code)"
        }
    },
    @{
        name = 'net cases run before core cases, which leave a changed core library behind'
        old = @{ file = 'tests\mutations.ps1'; find = "'host', 'net', 'core'"; replace = "'host', 'core', 'net'" }
        run = {
            foreach ($file in 'one', 'two') { Set-Text "$repo\src\$file.cpp" 'a' }
            foreach ($program in 'core_tests', 'net_tests') { Copy-Item (New-TestProgram) (New-Item -ItemType Directory -Force "$repo\build\bin\x64").FullName; Move-Item "$repo\build\bin\x64\one-test.exe" "$repo\build\bin\x64\$program.exe" -Force }
            $result = Invoke-Tool 'tests\mutations.ps1' ''
            Expect ($result.Text -match '(?s)mutation results.+ one  \[reactor_one\].+ two  \[engine_two\]') 'the net case comes first'
        }
    },
    @{
        name = 'net cases alone build the core library they need first'
        old = @{ file = 'tests\mutations.ps1'; find = "@('unison_core') + "; replace = '' }
        run = {
            Set-Text "$repo\src\one.cpp" 'a'
            Copy-Item (New-TestProgram) (New-Item -ItemType Directory -Force "$repo\build\bin\x64").FullName
            Move-Item "$repo\build\bin\x64\one-test.exe" "$repo\build\bin\x64\net_tests.exe" -Force
            Set-Text "$repo\tools\build.ps1" "param(`$Platforms, `$Only, [switch]`$SkipTests)`nAdd-Content '$world\built.txt' `$Only"
            [void](Invoke-Tool 'tests\mutations.ps1' '-Only net')
            $built = @(Get-Content "$world\built.txt")
            Expect ($built.Count -gt 1 -and $built[0] -like '*unison_core*' -and $built[1] -notlike '*unison_core*') "it built $($built -join ', then ')"
        }
    },
    @{
        name = 'twopc.ps1 still sends, runs and fetches'
        old = @{ file = 'tools\twopc.ps1'; find = "if (-not (Receive-File"; replace = "if ((Receive-File" }
        run = {
            Rename-Item $robot '192.168.1.90'
            $pc = Join-Path $world 'pcs\192.168.1.90'
            $first = Invoke-Tool 'tools\twopc.ps1' '-Pc robot -Action prepare'
            Expect ($first.Code -eq 0 -and $first.Text -like '*twopc-agent.ps1 *') 'prepare lists what it sent'
            Set-Text "$pc\work\foo_unison-twopc\queue\agent.ready" '1'
            Set-Text "$pc\on-sleep.ps1" "Get-ChildItem '$pc\work\foo_unison-twopc\queue\*.ps1' | ForEach-Object { Set-Content (`$_.FullName -replace 'ps1`$', 'txt') 'the answer' }"
            Expect ((Invoke-Tool 'tools\twopc.ps1' "-Pc robot -Command 'a step' -Key none").Text -like '*the answer*') 'a step gives its answer'
            Expect ((Invoke-Tool 'tools\twopc.ps1' "-Pc robot -Action shell -Command '6 * 7'").Text -like '*42*') 'shell gives its output'
            Set-Text "$pc\work\foo_unison-twopc\results\one\a.txt" 'fetched'
            $result = Invoke-Tool 'tools\twopc.ps1' '-Pc robot -Action fetch -Command one'
            Expect ($result.Text -like '*\one\a.txt*') 'fetch brings the results'
        }
    }
)

function Set-HostCases {
    $list = foreach ($case in 'first=caught', 'second=other', 'third=nothing', 'fourth=nothing') {
        $name, $word = $case -split '='
        "{ `"suite`": `"host`", `"name`": `"$name`", `"file`": `"src/$(if ($name -eq 'fourth') { 'one.cpp' } else { 'host/one.cpp' })`", `"find`": `"guard`", `"replace`": `"$word`", `"rig`": `"short`", `"filter`": `"the row keeps its text`" }"
    }
    Set-Text "$repo\tests\mutations.json" "[$($list -join ', ')]"
    foreach ($file in 'src\host\one.cpp', 'src\one.cpp') { Set-Text "$repo\$file" 'guard' }
    Set-Text "$repo\tools\desktop-task.ps1" @"
param(`$Name, `$Script, `$Out, `$TimeoutSeconds)
New-Item -ItemType Directory -Force `$Out | Out-Null
`$line = switch -Wildcard ([IO.File]::ReadAllText('$repo\src\host\one.cpp')) { '*caught' { 'FAIL: the row keeps its text ()' } 'other' { 'FAIL: something else' } default { 'pass: all' } }
[IO.File]::WriteAllText("`$Out\rig.log", "00:00:00.000   `$line")
if (`$line -like 'FAIL*') { exit 1 }
exit 0
"@
}

function New-TestProgram {
    $file = Join-Path $scratch 'one-test.exe'
    if (-not (Test-Path $file)) { Add-Type -TypeDefinition 'public class OneTest { public static int Main() { System.Console.WriteLine("1 tests, 0 failed"); return 0; } }' -OutputAssembly $file -OutputType ConsoleApplication }
    return $file
}

function Send-FirewallScripts {
    foreach ($file in 'firewall-remote.ps1', 'firewall-guard.ps1') { & "$standIn\scp.ps1" "$repo\tools\$file" "jon@vm.test:C:/work/foo_unison-fix/tools/$file" }
}

function Set-OtherGuard {
    Send-FirewallScripts
    foreach ($action in 'arm', 'on', 'allow -Programs C:\work\foo_unison-fix\rigs\a\other.exe') { [void](Invoke-Far 'vm.test' "powershell -NoProfile -File C:\work\foo_unison-fix\tools\firewall-remote.ps1 -Action $action") }
    if (-not (Test-Path "$vm\work\foo_unison-fw\state.json")) { throw 'the guard of the other run is not armed' }
}

function Set-OtherLan {
    Set-Text "$robot\work\foo_unison-lan\rigs\a\foobar2000.exe" ''
    Set-Text "$robot\tasks\foo_unison-lan" 'other'
}

function Copy-Tools {
    foreach ($folder in 'tools', 'tests') { New-Item -ItemType Directory -Force "$repo\$folder" | Out-Null }
    Copy-Item "$root\tools\*.ps*1" "$repo\tools" -Force
    Set-Text "$repo\tools\build.ps1" 'exit 0'
    Copy-Item "$root\tests\mutations.ps1" "$repo\tests" -Force
    Set-Text "$repo\tests\mutations.json" '[{ "suite": "net", "name": "one", "file": "src/one.cpp", "find": "a", "replace": "b", "filter": "reactor_one" }, { "suite": "core", "name": "two", "file": "src/two.cpp", "find": "a", "replace": "b", "filter": "engine_two" }]'
}

function Test-Case($check) {
    $script:missed = @()
    $script:treeId = (& git -C $repo rev-parse 'HEAD^{tree}')
    New-World
    if (Test-Path $mine) { Remove-Item $mine -Recurse -Force }
    try { & $check.run } catch { $script:missed += "stopped: $($_.Exception.Message) at line $($_.InvocationInfo.ScriptLineNumber)" }
    return ,$script:missed
}

$env:UNISON_WORLD = $world
$missed = @()
$treeId = ''
$lines = @()
if (Test-Path $mine) { throw "$mine is already there" }
if (Test-Path $scratch) { Remove-Item $scratch -Recurse -Force }
New-Item -ItemType Directory -Force $scratch, "$root\results\tools" | Out-Null
Copy-Tools
Set-Text "$repo\src\host\version.h" "#define UNISON_VERSION_MAJOR 1`n#define UNISON_VERSION_MINOR 2`n#define UNISON_VERSION_PATCH 3`n"
foreach ($rig in 'Rig.psm1', 'lan-main.ps1', 'lan-follower.ps1', 'robot-leader.ps1', 'robot-follower.ps1', 'robot-vm.ps1', 'firewall.ps1', 'twopc-agent.ps1') { Set-Text "$repo\tests\rigs\$rig" "'$rig'" }
cmd /c "git init -q $repo 2>&1 && git -C $repo add -A 2>&1 && git -C $repo -c user.name=test -c user.email=test@test commit -q -m tools 2>&1"
if ($LASTEXITCODE -ne 0) { throw 'the test repository could not be made' }

foreach ($file in 'foobar2000.org\downloads\foobar2000_v1.exe', 'runtime-14.26.28720\old.dll', 'components\fb1.6\one.dll') { Set-Text "$repo\extras\$file" $file }

$wanted = @($Only -split '\+' | Where-Object { $_ })
foreach ($word in $wanted) { if (@($checks | Where-Object { $_.name -like "*$word*" }).Count -eq 0) { throw "no check is named like '$word'" } }
foreach ($check in ($checks | Where-Object { $name = $_.name; $wanted.Count -eq 0 -or @($wanted | Where-Object { $name -like "*$_*" }).Count -gt 0 })) {
    Copy-Tools
    $now = Test-Case $check
    if ($now.Count -gt 0) { Copy-Item "$world\out.txt" "$root\results\tools\$($lines.Count).txt" -ErrorAction SilentlyContinue }
    $path = Join-Path $repo $check.old.file
    $text = [IO.File]::ReadAllText($path)
    $before = @('the text to put back is not there exactly once')
    if (($text -split [regex]::Escape($check.old.find)).Count -eq 2) {
        [IO.File]::WriteAllText($path, $text.Replace($check.old.find, $check.old.replace))
        $before = Test-Case $check
        $seen = $before.Count -gt 0
    } else {
        $seen = $false
    }
    $word = if ($now.Count -eq 0 -and $seen) { 'PASS' } else { 'FAIL' }
    $lines += "$word  $($check.name)"
    Write-Host $lines[-1]
    foreach ($item in $now) { $lines += "        now:      $item"; Write-Host $lines[-1] }
    if (-not $seen -and $before.Count -eq 0) { $before = @('NOT NOTICED') }
    foreach ($item in $before) { $lines += "        old line: $item"; Write-Host $lines[-1] }
}
if (Test-Path $mine) { Remove-Item $mine -Recurse -Force }
Remove-Item $scratch -Recurse -Force
$bad = @($lines | Where-Object { $_ -like 'FAIL*' }).Count
$good = @($lines | Where-Object { $_ -like 'PASS*' }).Count
$lines += "RESULT $(if ($bad -eq 0 -and $good -gt 0) { 'PASS' } else { 'FAIL' }): $good passed, $bad failed"
Write-Host $lines[-1]
[IO.File]::WriteAllLines("$root\results\tools\tools.txt", [string[]]$lines)
if ($bad -gt 0 -or $good -eq 0) { exit 1 }
exit 0

#requires -Version 5.1
$pc = $env:UNISON_PC
$env:APPDATA = "$pc\appdata"

function Read-State($name) { return [IO.File]::ReadAllText("$pc\state\$name") }
function Write-State($name, $value) { [IO.File]::WriteAllText("$pc\state\$name", "$value") }

function Start-Sleep {
    param([int]$Seconds, [int]$Milliseconds)
    if (Test-Path "$pc\on-sleep.ps1") { & "$pc\on-sleep.ps1" $Seconds }
}

function Get-PSDrive($name) { return [pscustomobject]@{ Name = $name; Free = [double](Read-State 'free') * 1GB } }

function Get-Process {
    param([string]$Name = '*', $ErrorAction)
    foreach ($line in [IO.File]::ReadAllLines("$pc\processes.txt")) {
        $id, $program, $session, $path = $line -split '\|'
        if ($program -like $Name) { [pscustomobject]@{ Id = [int]$id; Name = $program; SessionId = [int]$session; Path = $path; CPU = 0 } }
    }
}

function Stop-Process {
    param([int]$Id, [switch]$Force, $ErrorAction)
    process {
        $number = if ($Id) { $Id } else { $_.Id }
        [IO.File]::WriteAllLines("$pc\processes.txt", [string[]]@([IO.File]::ReadAllLines("$pc\processes.txt") | Where-Object { $_ -notlike "$number|*" }))
    }
}

function New-ScheduledTaskAction { param($Execute, $Argument, $WorkingDirectory) return $Argument }
function New-ScheduledTaskPrincipal { return 'principal' }
function New-ScheduledTaskSettingsSet { return 'settings' }
function New-ScheduledTaskTrigger { return 'trigger' }
function Register-ScheduledTask { param($TaskName, $Action, $Principal, $Trigger, $Settings, [switch]$Force) Set-Content "$pc\tasks\$TaskName" $Action; return 'registered' }
function Unregister-ScheduledTask { param($TaskName, $Confirm, $ErrorAction) Remove-Item "$pc\tasks\$TaskName" -ErrorAction SilentlyContinue }
function Stop-ScheduledTask { param($TaskName, $ErrorAction) }
function Get-ScheduledTaskInfo { param($TaskName) return [pscustomobject]@{ LastTaskResult = 0 } }

function Get-ScheduledTask {
    param($TaskName = '*', $ErrorAction)
    Get-ChildItem "$pc\tasks" -Filter $TaskName | ForEach-Object { [pscustomobject]@{ TaskName = $_.Name; State = 'Ready' } }
}

function New-Object {
    param($TypeName, $ArgumentList, $ComObject)
    if ($ComObject -ne 'Schedule.Service') { return Microsoft.PowerShell.Utility\New-Object @PSBoundParameters }
    $task = [pscustomobject]@{ State = [int](Read-State 'task-state'); LastTaskResult = 1 }
    $folder = [pscustomobject]@{ Task = $task } | Add-Member -PassThru ScriptMethod GetTask { param($name) $this.Task }
    return [pscustomobject]@{ Folder = $folder } | Add-Member -PassThru ScriptMethod Connect {} | Add-Member -PassThru ScriptMethod GetFolder { param($path) $this.Folder }
}

function Start-ScheduledTask {
    param($TaskName)
    if (Test-Path "$pc\no-result") { return }
    $robot = "$pc\work\foo_unison-robot"
    switch -Wildcard ($TaskName) {
        'foo_unison-robot-idle' { Set-Content "$robot\idle.txt" (Read-State 'idle') }
        'foo_unison-robot-close' { Get-Process foobar2000 | Stop-Process; Set-Content "$robot\close.txt" 'closed after a request, exit code 0' }
        'foo_unison-robot-start' { Add-Content "$pc\processes.txt" '77|foobar2000|1|C:\Program Files (x86)\foobar2000\foobar2000.exe'; Set-Content "$robot\start.txt" 'running: True' }
        default { if ((Get-Content "$pc\tasks\$TaskName" -Raw) -match '-Out "([^"]+)"') { [IO.File]::WriteAllText("$($Matches[1])\DONE", 'PASS') } }
    }
}

function Get-ItemProperty { param([string]$Path) return [pscustomobject]@{ Start = [int](Read-State "start-$(Split-Path -Leaf $Path)") } }
function Set-ItemProperty { param([string]$Path, $Name, $Value) Write-State "start-$(Split-Path -Leaf $Path)" $Value }
function Get-Service { param($Name) return [pscustomobject]@{ Name = $Name; Status = (Read-State "status-$Name") } }

function Start-Service {
    param($Name, $ErrorAction)
    if ((Read-State "loaded-$Name") -eq '4' -or ($Name -eq 'mpssvc' -and (Read-State 'status-BFE') -ne 'Running')) { return }
    Write-State "status-$Name" 'Running'
}

function Stop-Service { param($Name, [switch]$Force) foreach ($service in 'BFE', 'mpssvc') { Write-State "status-$service" 'Stopped' } }

function Restart-Computer {
    param([switch]$Force)
    foreach ($service in 'BFE', 'mpssvc') {
        Write-State "loaded-$service" (Read-State "start-$service")
        Write-State "status-$service" 'Stopped'
        Start-Service $service
    }
    Add-Content "$pc\restarts.txt" 'restart'
}

function Get-NetFirewallProfile {
    if ((Read-State 'status-mpssvc') -ne 'Running') { throw 'the firewall service does not run' }
    foreach ($name in 'Domain', 'Private', 'Public') {
        $enabled, $notify = (Read-State "profile-$name") -split ' '
        [pscustomobject]@{ Name = $name; Enabled = $enabled; NotifyOnListen = $notify; DefaultInboundAction = 'NotConfigured' }
    }
}

function Set-NetFirewallProfile {
    param([switch]$All, [string]$Name, $Enabled, $NotifyOnListen)
    if ((Read-State 'status-mpssvc') -ne 'Running') { throw 'the firewall service does not run' }
    foreach ($one in $(if ($All) { 'Domain', 'Private', 'Public' } else { $Name })) { Write-State "profile-$one" "$Enabled $NotifyOnListen" }
}

function Get-NetFirewallApplicationFilter { param($ErrorAction) Get-Content "$pc\rules.txt" | ForEach-Object { [pscustomobject]@{ Program = $_ } } }
function Get-NetFirewallRule { param($ErrorAction) process { [pscustomobject]@{ Name = $_.Program } } }
function New-NetFirewallRule { param($DisplayName, $Direction, $Action, $Program, $Profile) Add-Content "$pc\rules.txt" $Program }
function Remove-NetFirewallRule { param($Name) Set-Content "$pc\rules.txt" @(Get-Content "$pc\rules.txt" | Where-Object { $_ -ne $Name }) }
function Get-NetConnectionProfile { return [pscustomobject]@{ InterfaceAlias = 'Ethernet'; NetworkCategory = 'Private' } }
function Get-PnpDevice { }

function robocopy {
    & robocopy.exe @args
    if ((Test-Path "$pc\spoil-copy") -and $args[0] -like "$env:APPDATA*") { Set-Content "$($args[1])\playlists-v1.4\index.dat" 'half a list' }
}

function powershell {
    $file = $args[[Array]::IndexOf($args, '-File') + 1]
    $rest = @{}
    for ($index = [Array]::IndexOf($args, '-File') + 2; $index -lt $args.Count; $index += 2) { $rest[$args[$index].Substring(1)] = $args[$index + 1] }
    $folder = Split-Path -Parent (Split-Path -Parent $file)
    switch (Split-Path -Leaf $file) {
        'desktop-task.ps1' {
            New-Item -ItemType Directory -Force $rest.Out | Out-Null
            Set-Content "$($rest.Out)\rig.log" 'ran'
            if ($rest.Script -like '*\robot-leader.ps1') {
                [IO.File]::WriteAllText("$($rest.Out)\leader-names.txt", "Default`r`nMain set`r`n")
                Set-Content "$env:APPDATA\foobar2000\playlists-v1.4\index.dat" 'changed by the test'
                Set-Content "$env:APPDATA\foobar2000\foo_unison.dll" 'test build'
            }
            if (Test-Path "$pc\on-task.ps1") {
                & "$pc\on-task.ps1" $rest
                if ($LASTEXITCODE) { exit $LASTEXITCODE }
            }
            'RESULT PASS'
        }
        'firewall-remote.ps1' { try { & $file @rest } catch { Write-Host "firewall-remote.ps1: $($_.Exception.Message)"; exit 1 } }
        default {
            Add-Content "$pc\ran.txt" "$(Split-Path -Leaf $file)$(if ($env:UNISON_DESKTOP) { ' on the desktop' })"
            'build finished'
        }
    }
}

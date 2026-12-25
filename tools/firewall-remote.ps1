#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Action,
    [string]$Programs = ''
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$folder = 'C:\work\foo_unison-fw'
$alive = Join-Path $folder 'alive.txt'
$saved = Join-Path $folder 'state.json'
$services = 'HKLM:\SYSTEM\CurrentControlSet\Services'
$task = 'foo_unison-fw-guard'
$rigs = (Join-Path (Split-Path -Parent $PSScriptRoot) 'rigs') + '\'

function Get-OurRules {
    $filters = @(Get-NetFirewallApplicationFilter -ErrorAction SilentlyContinue | Where-Object { $_.Program -and $_.Program.StartsWith($rigs, [StringComparison]::OrdinalIgnoreCase) })
    return ,@($filters | ForEach-Object { $_ | Get-NetFirewallRule -ErrorAction SilentlyContinue })
}

function Remove-Guard {
    Stop-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $task -Confirm:$false -ErrorAction SilentlyContinue
    Remove-Item $folder -Recurse -Force -ErrorAction SilentlyContinue
}

function Save-State {
    if ((Get-Service mpssvc).Status -ne 'Running') { throw 'the firewall service is not running, so its profiles cannot be saved' }
    $state = @{
        services = @(foreach ($name in 'BFE', 'mpssvc') { @{ name = $name; start = (Get-ItemProperty "$services\$name").Start; running = ((Get-Service $name).Status -eq 'Running') } })
        profiles = @(Get-NetFirewallProfile | ForEach-Object { @{ name = $_.Name; enabled = "$($_.Enabled)"; notify = "$($_.NotifyOnListen)" } })
    }
    Set-Content -Path $saved -Value (ConvertTo-Json $state -Depth 3) -Encoding ascii
}

switch ($Action) {
    'report' {
        $service = Get-Service mpssvc
        foreach ($name in 'mpssvc', 'BFE') {
            $start = (Get-ItemProperty "$services\$name").Start
            "service $name status=$((Get-Service $name).Status) start=$start"
        }
        if ($service.Status -eq 'Running') {
            Get-NetFirewallProfile | ForEach-Object { "profile $($_.Name) enabled=$($_.Enabled) inbound=$($_.DefaultInboundAction) notify=$($_.NotifyOnListen)" }
            "rules for test installs: $((Get-OurRules).Count)"
        } else {
            'profiles: not readable while the firewall service is not running'
        }
        Get-NetConnectionProfile | ForEach-Object { "network $($_.InterfaceAlias) $($_.NetworkCategory)" }
        Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -like 'PCI\VEN_1234&DEV_1111*' } | ForEach-Object { "display $($_.FriendlyName) status=$($_.Status)" }
    }
    'arm' {
        try { New-Item -ItemType Directory $folder | Out-Null } catch { throw "$folder is there already: another run armed the guard, or one could not put the firewall back. Its state.json holds the state from before that run; run this script with -Action restore, compare, then with -Action disarm" }
        try {
            Save-State
            foreach ($file in 'firewall-guard.ps1', 'firewall-remote.ps1') { Copy-Item (Join-Path $PSScriptRoot $file) $folder }
            Set-Content -Path $alive -Value (Get-Date -Format s)
            $taskAction = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File $folder\firewall-guard.ps1"
            $taskTrigger = New-ScheduledTaskTrigger -AtStartup
            $taskPrincipal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
            $taskSettings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Hours 6) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
            Register-ScheduledTask -TaskName $task -Action $taskAction -Trigger $taskTrigger -Principal $taskPrincipal -Settings $taskSettings -Force | Out-Null
            Start-ScheduledTask -TaskName $task
        } catch {
            Remove-Guard
            throw
        }
        Start-Sleep -Seconds 2
        "guard $((Get-ScheduledTask -TaskName $task).State)"
    }
    'alive' {
        Set-Content -Path $alive -Value (Get-Date -Format s)
        "guard $((Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue).State)"
    }
    'disarm' {
        if (Test-Path (Join-Path $folder 'guard.log')) { Get-Content (Join-Path $folder 'guard.log') | ForEach-Object { "guard log: $_" } }
        Remove-Guard
        "guard removed: task $([bool](Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue)), folder $(Test-Path $folder)"
    }
    'on' { Set-NetFirewallProfile -All -Enabled True -NotifyOnListen True; 'firewall on, notices on' }
    'on-silent' { Set-NetFirewallProfile -All -Enabled True -NotifyOnListen False; 'firewall on, notices off' }
    'off' { Set-NetFirewallProfile -All -Enabled False -NotifyOnListen False; 'firewall off, notices off' }
    'allow' {
        foreach ($program in ($Programs -split ';' | Where-Object { $_ })) {
            New-NetFirewallRule -DisplayName 'foo_unison test install' -Direction Inbound -Action Allow -Program $program -Profile Any | Out-Null
            "allowed $program"
        }
    }
    'clear-rules' {
        $ours = Get-OurRules
        foreach ($rule in $ours) { Remove-NetFirewallRule -Name $rule.Name }
        "removed $($ours.Count) rule(s) for test installs"
    }
    'disable-service' {
        Set-ItemProperty "$services\mpssvc" -Name Start -Value 4
        'firewall service set to disabled (takes effect at the next start of Windows)'
    }
    'stop-bfe' {
        Stop-Service BFE -Force
        "base filtering engine $((Get-Service BFE).Status)"
    }
    'restore' {
        $state = Get-Content $saved -Raw | ConvertFrom-Json
        foreach ($service in $state.services) {
            Set-ItemProperty "$services\$($service.name)" -Name Start -Value $service.start
            if ($service.running) { Start-Service $service.name -ErrorAction SilentlyContinue }
            "service $($service.name) start=$($service.start), now $((Get-Service $service.name).Status)"
        }
        if ((Get-Service mpssvc).Status -eq 'Running') {
            foreach ($old in $state.profiles) {
                Set-NetFirewallProfile -Name $old.name -Enabled $old.enabled -NotifyOnListen $old.notify
                "profile $($old.name) enabled=$($old.enabled) notify=$($old.notify)"
            }
        } else {
            'the firewall service is not running: its profiles can only be put back after a restart'
        }
    }
    'reboot' { Restart-Computer -Force }
    default { throw "unknown action $Action" }
}

#requires -Version 5.1

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$root = Split-Path -Parent $PSScriptRoot
$who = ''
$locks = ''
$yield = 0
$held = @()
$stage = ''
$options = @()

function Initialize-Tools {
    param([string]$Owner, [string]$Key, [string]$LockFolder = '', [int]$YieldSeconds = 90)
    $script:who = $Owner
    $script:locks = $LockFolder
    $script:yield = $YieldSeconds
    $script:options = @('-i', $Key, '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=15', '-o', 'LogLevel=ERROR')
}

function Write-Step($text) {
    Write-Host ("==== {0} {1}" -f (Get-Date -Format 'HH:mm:ss'), $text)
}

function Invoke-Ssh($target, $command) {
    & ssh @options $target $command
}

function Get-Remote($target, $command) {
    $output = Invoke-Ssh $target $command
    if ($LASTEXITCODE -ne 0) { throw "remote command failed on $target ($LASTEXITCODE): $command" }
    return $output
}

function Invoke-Remote($target, $command, $show = '') {
    Invoke-Ssh $target $command | Where-Object { $_ -match $show } | Out-Host
    return $LASTEXITCODE
}

function Read-Remote($target, $command) {
    $ErrorActionPreference = 'SilentlyContinue'
    $output = & ssh @options $target $command 2>$null
    if ($LASTEXITCODE -eq 0) { return ($output -join '').Trim() }
    return ''
}

function Start-Remote($target, $command) {
    return Start-Job -ScriptBlock {
        param($options, $target, $command)
        & ssh @options $target $command 2>&1 | ForEach-Object { "$_" }
        "EXIT $LASTEXITCODE"
    } -ArgumentList $options, $target, $command
}

function Wait-Remote {
    param($Job, [int]$TimeoutSeconds, [string]$Show = '', [scriptblock]$Alive = {}, [int]$EverySeconds = 60)
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    $code = -1
    do {
        $ended = Wait-Job $Job -Timeout $EverySeconds
        try { & $Alive | Out-Null } catch { Write-Step "no sign of life given: $($_.Exception.Message)" }
        foreach ($line in @(Receive-Job $Job)) {
            if ($line -match '^EXIT (-?\d+)$') { $code = [int]$Matches[1] } elseif ($line -match $Show) { Write-Host $line }
        }
    } until ($ended -or (Get-Date) -ge $deadline)
    Remove-Job $Job -Force
    return $code
}

function Send-File($target, $local, $remotePath) {
    & scp @options -q $local "${target}:$remotePath"
    if ($LASTEXITCODE -ne 0) { throw "sending $local to $target failed" }
}

function Receive-File($target, $remotePath, $local) {
    & scp @options -q -r "${target}:$remotePath" $local
    if ($LASTEXITCODE -eq 0) { return $true }
    Write-Host "could not fetch $remotePath from $target"
    return $false
}

function Copy-Remote($fromTarget, $from, $toTarget, $to) {
    & scp @options -q -3 "${fromTarget}:$from" "${toTarget}:$to"
    if ($LASTEXITCODE -ne 0) { throw "copying $from from $fromTarget to $toTarget failed" }
}

function Get-RunningPrograms($target, $names) {
    $running = @(Get-Remote $target 'Get-Process | Where-Object { $_.SessionId -ne 0 } | Select-Object -ExpandProperty Name | Sort-Object -Unique')
    return @($running | Where-Object { $program = $_; @($names | Where-Object { $program -like "$_*" }).Count -gt 0 })
}

function New-RemoteFolder($target, $folder, $children) {
    $list = "'" + ($children -join "', '") + "'"
    $answer = (Get-Remote $target "cmd /c mkdir $folder; if (`$LASTEXITCODE -eq 0) { foreach (`$child in $list) { New-Item -ItemType Directory -Force (Join-Path '$folder' `$child) | Out-Null }; 'made' } else { 'there' }") -join ''
    if ($answer.Trim() -ne 'made') { throw "$folder is already on $target, so another run uses it or was killed; nothing was changed there" }
}

function Get-TaskWait($task, $seconds) {
    return "`$scheduler = New-Object -ComObject Schedule.Service; `$scheduler.Connect(); `$deadline = (Get-Date).AddSeconds($seconds); " +
        "while ((Get-Date) -lt `$deadline -and `$(try { `$scheduler.GetFolder('\').GetTask('$task').State -eq 4 } catch { `$false })) { Start-Sleep -Milliseconds 500 }; "
}

function Remove-RemoteTask($target, $tasks) {
    $list = "'" + ($tasks -join "', '") + "'"
    [void](Get-Remote $target "foreach (`$task in $list) { Stop-ScheduledTask -TaskName `$task -ErrorAction SilentlyContinue; Unregister-ScheduledTask -TaskName `$task -Confirm:`$false -ErrorAction SilentlyContinue }; 'ok'")
}

function Remove-RemoteFolder($target, $folder, $tasks) {
    Remove-RemoteTask $target $tasks
    $list = "'" + ($tasks -join "', '") + "'"
    $left = @(Get-Remote $target "Get-Process foobar2000 -ErrorAction SilentlyContinue | Where-Object { `$_.Path -and `$_.Path.StartsWith('$folder\', 'OrdinalIgnoreCase') } | Stop-Process -Force; Start-Sleep -Seconds 1; if (Test-Path $folder) { Remove-Item $folder -Recurse -Force }; @(Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $list -contains `$_.TaskName } | ForEach-Object { 'task ' + `$_.TaskName }) + @(Get-Item $folder -ErrorAction SilentlyContinue | ForEach-Object { 'folder ' + `$_.FullName })")
    if ($left.Count -gt 0) { throw "left on ${target}: $($left -join ', ')" }
    Write-Step "$folder is gone from $target"
}

function Get-Stage {
    if (-not $script:stage) {
        $path = "C:\work\foo_unison-stage-$([guid]::NewGuid())"
        New-Item -ItemType Directory $path | Out-Null
        $script:stage = $path
    }
    return $script:stage
}

function Remove-Stage {
    if ($script:stage) { Remove-Item $script:stage -Recurse -Force }
    $script:stage = ''
}

function Get-TreeId($tree) {
    if ($tree -ne 'working') {
        $id = & git -C $root rev-parse "$tree^{tree}"
        if ($LASTEXITCODE -ne 0) { throw "git rev-parse failed for $tree" }
        return $id
    }
    $env:GIT_INDEX_FILE = Join-Path (Get-Stage) 'index'
    try {
        & git -C $root read-tree HEAD
        if ($LASTEXITCODE -ne 0) { throw 'git read-tree failed' }
        & git -C $root add -A
        if ($LASTEXITCODE -ne 0) { throw 'git add failed' }
        $id = & git -C $root write-tree
        if ($LASTEXITCODE -ne 0) { throw 'git write-tree failed' }
        return $id
    } finally {
        Remove-Item Env:\GIT_INDEX_FILE
    }
}

function Get-LockHolder($path) {
    $files = @(Get-ChildItem $path -File -Force -ErrorAction SilentlyContinue | Sort-Object Name)
    if ($files.Count -eq 0) { return 'there is no file in it that says by whom' }
    foreach ($file in $files) {
        $line = Get-Content $file.FullName -TotalCount 50 -ErrorAction SilentlyContinue | Where-Object { $_.Trim() } | Select-Object -First 1
        if ($line) { return $line.Trim().Substring(0, [Math]::Min(200, $line.Trim().Length)) }
    }
    return "its files are empty ($($files.Name -join ', '))"
}

function Enter-Lock($name, $purpose) {
    $path = Join-Path $script:locks $name
    Push-Location $env:SystemRoot
    & cmd.exe /d /c "mkdir ""$path"" >nul 2>nul"
    Pop-Location
    if ($LASTEXITCODE -ne 0) { throw "lock $name is held: $(Get-LockHolder $path)" }
    $script:held += $name
    Set-Content -Path (Join-Path $path 'holder.txt') -Value ("{0} {1} {2}" -f $script:who, (Get-Date -Format 's'), $purpose) -Encoding ascii
    Write-Step "lock $name taken"
}

function Exit-Locks {
    foreach ($name in $script:held) {
        try {
            Rename-Item -Path (Join-Path $script:locks $name) -NewName ("{0}.released-{1}-{2}" -f $name, $script:who, (Get-Date -Format 'MMdd-HHmmss'))
            Write-Step "lock $name released"
        } catch {
            Write-Host "LOCK $name WAS NOT RELEASED: $($_.Exception.Message)"
        }
    }
    $script:held = @()
}

function Get-YieldRest {
    $now = Get-Date
    $last = Get-ChildItem $script:locks -Directory -Filter 'win-build.released-foo_unison-*' -ErrorAction SilentlyContinue | ForEach-Object {
        $when = [datetime]::MinValue
        $text = "$($now.Year)-" + $_.Name.Substring($_.Name.Length - 11)
        if ([datetime]::TryParseExact($text, 'yyyy-MMdd-HHmmss', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$when)) {
            if ($when -gt $now) { $when.AddYears(-1) } else { $when }
        }
    } | Sort-Object | Select-Object -Last 1
    if (-not $last) { return 0 }
    return [Math]::Max(0, [int]($script:yield - ($now - $last).TotalSeconds))
}

function Enter-Locks($names, $purpose, $waitMinutes) {
    $deadline = (Get-Date).AddMinutes($waitMinutes)
    $told = ''
    New-Item -ItemType Directory -Force $script:locks | Out-Null
    for (;;) {
        $rest = Get-YieldRest
        if ($rest -gt 0) {
            Write-Step "leaving the VM to others for $rest s after this project's last turn"
            Start-Sleep -Seconds $rest
        }
        try {
            foreach ($name in $names) { Enter-Lock $name $purpose }
            return
        } catch {
            foreach ($name in $script:held) { Remove-Item (Join-Path $script:locks $name) -Recurse -Force }
            $script:held = @()
            if ((Get-Date) -ge $deadline) { throw }
            if ($told -ne $_.Exception.Message) {
                $told = $_.Exception.Message
                Write-Step "waiting up to $waitMinutes min: $told"
            }
            Start-Sleep -Seconds 5
        }
    }
}

function Invoke-Firewall($target, $folder, $action, $programs = '') {
    $command = "powershell -NoProfile -ExecutionPolicy Bypass -File $folder\tools\firewall-remote.ps1 -Action $action"
    if ($programs) { $command += " -Programs '$programs'" }
    $output = @(Invoke-Ssh $target $command)
    $code = $LASTEXITCODE
    if ($action -ne 'alive') { $output | ForEach-Object { Write-Host "    $_" } }
    if ($code -ne 0) { throw "firewall action $action failed ($code)" }
    return ,$output
}

function Save-Firewall($target, $folder, $results) {
    Write-Step 'saving the firewall state, and arming the guard that puts it back when contact is lost for 15 minutes'
    $before = Invoke-Firewall $target $folder 'report'
    Set-Content -Path (Join-Path $results 'before.txt') -Value $before -Encoding utf8
    [void](Invoke-Firewall $target $folder 'arm')
}

function Restore-Firewall($target, $folder, $results) {
    [void](Invoke-Firewall $target $folder 'restore')
    [void](Invoke-Firewall $target $folder 'clear-rules')
    $after = Invoke-Firewall $target $folder 'report'
    Set-Content -Path (Join-Path $results 'after.txt') -Value $after -Encoding utf8
    $states = foreach ($file in 'before.txt', 'after.txt') { @(Get-Content (Join-Path $results $file) -Encoding UTF8 | Where-Object { $_ -notlike 'display *' }) -join "`n" }
    [void](Invoke-Firewall $target $folder 'disarm')
    if ($states[0] -ne $states[1]) { throw "THE FIREWALL OF THE VM DIFFERS FROM BEFORE: compare before.txt and after.txt in $results" }
    Write-Step 'the firewall of the VM is back exactly as before'
}

Export-ModuleMember -Function *

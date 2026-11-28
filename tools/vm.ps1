#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Task,
    [string]$Tree = 'working',
    [switch]$Build,
    [switch]$Package,
    [string]$BuildArguments = '',
    [string]$Script = '',
    [string]$ScriptArguments = '',
    [string[]]$Rig = @(),
    [string]$RigArguments = '',
    [int]$RigTimeoutSeconds = 600,
    [switch]$Clean,
    [switch]$Quiet,
    [int]$WaitMinutes = 45,
    [int]$YieldSeconds = 90,
    [string]$VmHost = '192.168.1.93',
    [string]$Key = (Join-Path $env:USERPROFILE '.ssh\egm-vm-testing.key'),
    [string]$LockFolder = 'C:\work\LOCKS',
    [int]$MinimumFreeGb = 60
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$root = Split-Path -Parent $PSScriptRoot
$who = "foo_unison-$Task"
$remote = "C:\work\$who"
$remoteUnix = "C:/work/$who"
$stage = "C:\work\$who"
$results = Join-Path $root "build\vm\$Task"
$target = "jon@$VmHost"
$sshOptions = @('-i', $Key, '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=15', '-o', 'LogLevel=ERROR')
$held = @()
$failed = $false

function Write-Step($text) {
    Write-Host ("==== {0} {1}" -f (Get-Date -Format 'HH:mm:ss'), $text)
}

function Invoke-Remote($command) {
    if ($Quiet) {
        & ssh @sshOptions $target $command | Where-Object { $_ -match 'FAIL|RESULT|TIMEOUT|finished|warning|error|tests, |leftover| size |CAUGHT|MISSED|DID NOT BUILD|NOT RUN' } | Out-Host
    } else {
        & ssh @sshOptions $target $command | Out-Host
    }
    return $LASTEXITCODE
}

function Get-Remote($command) {
    $output = & ssh @sshOptions $target $command
    if ($LASTEXITCODE -ne 0) { throw "remote command failed ($LASTEXITCODE): $command" }
    return $output
}

function Send-File($local, $remotePath) {
    & scp @sshOptions -q $local "${target}:$remotePath"
    if ($LASTEXITCODE -ne 0) { throw "scp failed for $local" }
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
        $path = Join-Path $LockFolder $name
        Rename-Item -Path $path -NewName ("{0}.released-{1}-{2}" -f $name, $who, (Get-Date -Format 'MMdd-HHmmss'))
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

function Send-Tree {
    New-Item -ItemType Directory -Force $stage | Out-Null
    $tar = Join-Path $stage 'tree.tar'
    if ($Tree -eq 'working') {
        $env:GIT_INDEX_FILE = Join-Path $stage 'index'
        try {
            & git -C $root read-tree HEAD
            if ($LASTEXITCODE -ne 0) { throw 'git read-tree failed' }
            & git -C $root add -A
            if ($LASTEXITCODE -ne 0) { throw 'git add failed' }
            $treeId = & git -C $root write-tree
            if ($LASTEXITCODE -ne 0) { throw 'git write-tree failed' }
        } finally {
            Remove-Item Env:\GIT_INDEX_FILE
        }
    } else {
        $treeId = & git -C $root rev-parse "$Tree^{tree}"
        if ($LASTEXITCODE -ne 0) { throw "git rev-parse failed for $Tree" }
    }
    Write-Step "tree $treeId ($Tree)"
    & git -C $root archive --format=tar -o $tar $treeId
    if ($LASTEXITCODE -ne 0) { throw 'git archive failed' }
    [void](Get-Remote "New-Item -ItemType Directory -Force $remote | Out-Null")
    Send-File $tar "$remoteUnix/tree.tar"
    $unpack = "Get-ChildItem $remote -Force | Where-Object { 'build','cache','tree.tar' -notcontains `$_.Name } | Remove-Item -Recurse -Force; cmd /c 'tar xf $remote\tree.tar -C $remote'; if (`$LASTEXITCODE -ne 0) { exit 9 }; Remove-Item $remote\tree.tar; Set-Content $remote\tree-id.txt '$treeId'"
    if ((Invoke-Remote $unpack) -ne 0) { throw 'unpacking the tree on the VM failed' }
}

function Send-Cache {
    $present = @(Get-Remote "New-Item -ItemType Directory -Force $remote\cache\oldrt | Out-Null; Get-ChildItem $remote\cache -File -Recurse | ForEach-Object { `$_.Name }")
    $installers = Get-ChildItem (Join-Path $root 'extras\foobar2000.org\downloads') -Filter 'foobar2000*.exe'
    foreach ($installer in $installers) {
        if ($present -notcontains $installer.Name) {
            Write-Step "sending $($installer.Name)"
            Send-File $installer.FullName "$remoteUnix/cache/$($installer.Name)"
        }
    }
    foreach ($dll in (Get-ChildItem (Join-Path $root 'extras\runtime-14.26.28720') -Filter '*.dll')) {
        if ($present -notcontains $dll.Name) { Send-File $dll.FullName "$remoteUnix/cache/oldrt/$($dll.Name)" }
    }
    $components = Join-Path $root 'extras\components'
    if ((Test-Path $components) -and ((Get-Remote "Test-Path $remote\cache\components\fb1.6") -join '') -ne 'True') {
        Write-Step 'sending the component sets'
        $tar = Join-Path $stage 'components.tar'
        & (Join-Path $env:SystemRoot 'System32\tar.exe') -cf $tar -C (Join-Path $root 'extras') components
        if ($LASTEXITCODE -ne 0) { throw 'packing the component sets failed' }
        Send-File $tar "$remoteUnix/cache/components.tar"
        Remove-Item $tar -Force
        if ((Invoke-Remote "cmd /c 'tar xf $remote\cache\components.tar -C $remote\cache'; if (`$LASTEXITCODE -ne 0) { exit 9 }; Remove-Item $remote\cache\components.tar") -ne 0) { throw 'unpacking the component sets on the VM failed' }
    }
}

function Get-Results {
    if (Test-Path $results) { Remove-Item $results -Recurse -Force }
    New-Item -ItemType Directory -Force $results | Out-Null
    foreach ($item in 'build/logs', 'build/package', 'build/report.txt', 'results', 'tree-id.txt') {
        $exists = (Get-Remote "Test-Path $remote\$($item.Replace('/', '\'))") -join ''
        if ($exists.Trim() -ne 'True') { continue }
        & scp @sshOptions -q -r "${target}:$remoteUnix/$item" $results
        if ($LASTEXITCODE -ne 0) { Write-Host "could not fetch $item" }
    }
    Write-Step "results in $results"
}

try {
    if ($Clean -and -not $Build -and $Rig.Count -eq 0) {
        Write-Step "removing $remote on the VM"
        [void](Invoke-Remote "if (Test-Path $remote) { Remove-Item $remote -Recurse -Force }; Unregister-ScheduledTask -TaskName $who -Confirm:`$false -ErrorAction SilentlyContinue; Test-Path $remote")
        exit 0
    }

    $free = [double]((Get-Remote '(Get-PSDrive C).Free / 1GB') -join '')
    Write-Step ("VM disk free: {0:N1} GB" -f $free)
    if ($free -lt $MinimumFreeGb) { throw "the VM has under $MinimumFreeGb GB free" }

    $deadline = (Get-Date).AddMinutes($WaitMinutes)
    $told = $false
    for (;;) {
        $rest = Get-YieldRest
        if ($rest -gt 0) {
            Write-Step "leaving the VM to others for $rest s after this project's last turn"
            Start-Sleep -Seconds $rest
        }
        try {
            Enter-Lock 'win-build' 'build and tests'
            if ($Rig.Count -gt 0) { Enter-Lock 'win-desktop' 'foobar2000 test installs on the desktop' }
            break
        } catch {
            foreach ($name in $held) { Remove-Item (Join-Path $LockFolder $name) -Recurse -Force }
            $held = @()
            if ((Get-Date) -ge $deadline) { throw }
            if (-not $told) { Write-Step "waiting up to $WaitMinutes min: $($_.Exception.Message)"; $told = $true }
            Start-Sleep -Seconds 20
        }
    }

    Send-Tree
    if ($Build) {
        Write-Step 'building on the VM'
        $arguments = if ($Package) { "-Package $BuildArguments" } else { $BuildArguments }
        $code = Invoke-Remote "powershell -NoProfile -ExecutionPolicy Bypass -File $remote\tools\build.ps1 $arguments"
        if ($code -ne 0) { $failed = $true; Write-Step "build failed ($code)" }
    }
    if (-not $failed -and $Script) {
        Write-Step "running $Script on the VM"
        $code = Invoke-Remote "powershell -NoProfile -ExecutionPolicy Bypass -File $remote\$Script $ScriptArguments"
        if ($code -ne 0) { $failed = $true; Write-Step "$Script failed ($code)" }
    }
    if (-not $failed -and $Rig.Count -gt 0) {
        Send-Cache
        foreach ($name in $Rig) {
            Write-Step "rig $name"
            $code = Invoke-Remote "powershell -NoProfile -ExecutionPolicy Bypass -File $remote\tools\desktop-task.ps1 -Name $who -Script $remote\tests\rigs\$name.ps1 -Out $remote\results\$name -TimeoutSeconds $RigTimeoutSeconds $RigArguments"
            if ($code -ne 0) { $failed = $true; Write-Step "rig $name failed ($code)" }
        }
    }
    Get-Results
    if ($Clean) {
        Write-Step "removing $remote on the VM"
        [void](Invoke-Remote "Remove-Item $remote -Recurse -Force")
    }
} catch {
    $failed = $true
    Write-Host "FAILED: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace
} finally {
    Exit-Locks
    if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
}
if ($failed) { exit 1 }
exit 0

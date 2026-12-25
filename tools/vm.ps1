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
    [switch]$Desktop,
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

Import-Module (Join-Path $PSScriptRoot 'common.psm1') -Force

$root = Split-Path -Parent $PSScriptRoot
$who = "foo_unison-$Task"
$remote = "C:\work\$who"
$remoteUnix = "C:/work/$who"
$results = Join-Path $root "build\vm\$Task"
$target = "jon@$VmHost"
$show = if ($Quiet) { 'FAIL|RESULT|TIMEOUT|finished|warning|error|tests, |leftover| size |CAUGHT|MISSED|DID NOT BUILD|NOT RUN' } else { '' }
$onlyClean = $Clean -and -not ($Build -or $Script -or $Rig.Count -gt 0)
$needsDesktop = $Desktop -or $Rig.Count -gt 0
$locks = if ($Clean -or $needsDesktop) { @('win-build', 'win-desktop') } else { @('win-build') }
$failed = $false
Initialize-Tools $who $Key $LockFolder $YieldSeconds

function Send-Tree {
    $tar = Join-Path (Get-Stage) 'tree.tar'
    $treeId = Get-TreeId $Tree
    Write-Step "tree $treeId ($Tree)"
    & git -C $root archive --format=tar -o $tar $treeId
    if ($LASTEXITCODE -ne 0) { throw 'git archive failed' }
    [void](Get-Remote $target "New-Item -ItemType Directory -Force $remote | Out-Null")
    Send-File $target $tar "$remoteUnix/tree.tar"
    $unpack = "Get-ChildItem $remote -Force | Where-Object { 'build','cache','tree.tar' -notcontains `$_.Name } | Remove-Item -Recurse -Force; cmd /c 'tar xf $remote\tree.tar -C $remote'; if (`$LASTEXITCODE -ne 0) { exit 9 }; Remove-Item $remote\tree.tar; Set-Content $remote\tree-id.txt '$treeId'"
    if ((Invoke-Remote $target $unpack $show) -ne 0) { throw 'unpacking the tree on the VM failed' }
}

function Send-Cache {
    $present = @(Get-Remote $target "New-Item -ItemType Directory -Force $remote\cache\oldrt, $remote\cache\releases | Out-Null; Get-ChildItem $remote\cache -File -Recurse | ForEach-Object { `$_.Name }")
    $installers = Get-ChildItem (Join-Path $root 'extras\foobar2000.org\downloads') -Filter 'foobar2000*.exe'
    foreach ($installer in $installers) {
        if ($present -notcontains $installer.Name) {
            Write-Step "sending $($installer.Name)"
            Send-File $target $installer.FullName "$remoteUnix/cache/$($installer.Name)"
        }
    }
    foreach ($dll in (Get-ChildItem (Join-Path $root 'extras\runtime-14.26.28720') -Filter '*.dll')) {
        if ($present -notcontains $dll.Name) { Send-File $target $dll.FullName "$remoteUnix/cache/oldrt/$($dll.Name)" }
    }
    foreach ($release in @(Get-ChildItem (Join-Path $root 'extras\releases\*.fb2k-component') -ErrorAction SilentlyContinue)) {
        if ($present -notcontains $release.Name) { Send-File $target $release.FullName "$remoteUnix/cache/releases/$($release.Name)" }
    }
    $components = Join-Path $root 'extras\components'
    if ((Test-Path $components) -and ((Get-Remote $target "Test-Path $remote\cache\components\fb1.6") -join '') -ne 'True') {
        Write-Step 'sending the component sets'
        $tar = Join-Path (Get-Stage) 'components.tar'
        & (Join-Path $env:SystemRoot 'System32\tar.exe') -cf $tar -C (Join-Path $root 'extras') components
        if ($LASTEXITCODE -ne 0) { throw 'packing the component sets failed' }
        Send-File $target $tar "$remoteUnix/cache/components.tar"
        if ((Invoke-Remote $target "cmd /c 'tar xf $remote\cache\components.tar -C $remote\cache'; if (`$LASTEXITCODE -ne 0) { exit 9 }; Remove-Item $remote\cache\components.tar" $show) -ne 0) { throw 'unpacking the component sets on the VM failed' }
    }
}

function Get-Results {
    if (Test-Path $results) { Remove-Item $results -Recurse -Force }
    New-Item -ItemType Directory -Force $results | Out-Null
    foreach ($item in 'build/logs', 'build/package', 'build/report.txt', 'results', 'tree-id.txt') {
        $exists = (Get-Remote $target "Test-Path $remote\$($item.Replace('/', '\'))") -join ''
        if ($exists.Trim() -eq 'True') { [void](Receive-File $target "$remoteUnix/$item" $results) }
    }
    Write-Step "results in $results"
}

function Invoke-Vm($file, $arguments) {
    $mark = if ($Desktop) { "`$env:UNISON_DESKTOP = '1'; " } else { '' }
    return Invoke-Remote $target "${mark}powershell -NoProfile -ExecutionPolicy Bypass -File $remote\$file $arguments" $show
}

try {
    if (-not $onlyClean) {
        $free = [double]((Get-Remote $target '(Get-PSDrive C).Free / 1GB') -join '')
        Write-Step ("VM disk free: {0:N1} GB" -f $free)
        if ($free -lt $MinimumFreeGb) { throw "the VM has under $MinimumFreeGb GB free" }
    }
    Enter-Locks $locks 'build and tests' $WaitMinutes
    if (-not $onlyClean) {
        Send-Tree
        if ($Build) {
            Write-Step 'building on the VM'
            $arguments = if ($Package) { "-Package $BuildArguments" } else { $BuildArguments }
            $code = Invoke-Vm 'tools\build.ps1' $arguments
            if ($code -ne 0) { $failed = $true; Write-Step "build failed ($code)" }
        }
        if (-not $failed -and $needsDesktop) { Send-Cache }
        if (-not $failed -and $Script) {
            Write-Step "running $Script on the VM"
            $code = Invoke-Vm $Script $ScriptArguments
            if ($code -ne 0) { $failed = $true; Write-Step "$Script failed ($code)" }
        }
        if (-not $failed) {
            foreach ($name in $Rig) {
                Write-Step "rig $name"
                $code = Invoke-Vm 'tools\desktop-task.ps1' "-Name $who -Script $remote\tests\rigs\$name.ps1 -Out $remote\results\$name -TimeoutSeconds $RigTimeoutSeconds $RigArguments"
                if ($code -ne 0) { $failed = $true; Write-Step "rig $name failed ($code)" }
            }
        }
        Get-Results
    }
    if ($Clean) { Remove-RemoteFolder $target $remote @($who) }
} catch {
    $failed = $true
    Write-Host "FAILED: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace
} finally {
    Exit-Locks
    Remove-Stage
}
if ($failed) { exit 1 }
exit 0

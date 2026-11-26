Set-StrictMode -Version 2

$script:logFile = $null
$script:failures = 0
$script:sevenZip = 'C:\Program Files\7-Zip\7z.exe'

function Start-RigRun {
    param([string]$Out)
    New-Item -ItemType Directory -Force $Out | Out-Null
    $script:logFile = Join-Path $Out 'rig.log'
    $script:failures = 0
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
}

function Write-Rig {
    param([string]$Text)
    $line = '{0} {1}' -f (Get-Date -Format 'HH:mm:ss.fff'), $Text
    [IO.File]::AppendAllText($script:logFile, $line + "`r`n", (New-Object Text.UTF8Encoding $false))
}

function Assert-Rig {
    param([bool]$Condition, [string]$Text)
    if ($Condition) {
        Write-Rig "  pass: $Text"
    } else {
        $script:failures++
        Write-Rig "  FAIL: $Text"
    }
}

function Complete-RigRun {
    param([string]$Out)
    $result = if ($script:failures -eq 0) { 'PASS' } else { 'FAIL' }
    Write-Rig "finished: $result, $($script:failures) failed checks"
    [IO.File]::WriteAllText((Join-Path $Out 'DONE'), $result)
}

function Save-RigScreenshot {
    param([string]$Path)
    try {
        $bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
        $bitmap = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
        $graphics.CopyFromScreen($bounds.Left, $bounds.Top, 0, 0, $bitmap.Size)
        $bitmap.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
        $graphics.Dispose()
        $bitmap.Dispose()
    } catch {
        Write-Rig "screenshot failed: $($_.Exception.Message)"
    }
}

function New-Rig {
    param([string]$Root, [string]$Name, [string]$Installer, [string]$Platform)
    $dir = Join-Path $Root $Name
    if (Test-Path $dir) { Remove-Item $dir -Recurse -Force }
    & $script:sevenZip x $Installer "-o$dir" -y | Out-Null
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path (Join-Path $dir 'foobar2000.exe'))) { throw "could not unpack $Installer into $dir" }
    [IO.File]::WriteAllBytes((Join-Path $dir 'portable_mode_enabled'), (New-Object byte[] 0))
    New-Item -ItemType Directory -Force (Join-Path $dir 'components') | Out-Null
    return [pscustomobject]@{
        Name = $Name
        Dir = $dir
        Exe = Join-Path $dir 'foobar2000.exe'
        Profile = Join-Path $dir 'profile'
        Driver = Join-Path $dir 'profile\unison-testdriver'
        Platform = $Platform
        Process = $null
        Counter = 0
    }
}

function Set-RigOldRuntime {
    param($Rig, [string]$RuntimeFolder)
    $before = (Get-Item (Join-Path $Rig.Dir 'msvcp140.dll')).VersionInfo.FileVersion
    Remove-Item (Join-Path $Rig.Dir 'msvcp140_atomic_wait.dll'), (Join-Path $Rig.Dir 'vcruntime140_threads.dll') -Force -ErrorAction SilentlyContinue
    Copy-Item (Join-Path $RuntimeFolder '*.dll') $Rig.Dir -Force
    $after = (Get-Item (Join-Path $Rig.Dir 'msvcp140.dll')).VersionInfo.FileVersion
    Write-Rig "  runtime in $($Rig.Name): was $before, now $after"
    return $after
}

function Add-RigComponent {
    param($Rig, [string]$Dll)
    Copy-Item $Dll (Join-Path $Rig.Dir 'components') -Force
}

function Remove-RigComponent {
    param($Rig, [string]$FileName)
    Remove-Item (Join-Path $Rig.Dir "components\$FileName") -Force -ErrorAction SilentlyContinue
}

function Start-Rig {
    param($Rig, [int]$TimeoutSeconds = 60)
    $ready = Join-Path $Rig.Driver 'ready'
    Remove-Item $ready -Force -ErrorAction SilentlyContinue
    Remove-Item (Join-Path $Rig.Profile 'running') -Force -ErrorAction SilentlyContinue
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $Rig.Process = Start-Process $Rig.Exe -WorkingDirectory $Rig.Dir -PassThru
    while (-not (Test-Path $ready)) {
        if ($Rig.Process.HasExited) { Write-Rig "  $($Rig.Name) exited during start, code $($Rig.Process.ExitCode)"; return -1 }
        if ($watch.Elapsed.TotalSeconds -gt $TimeoutSeconds) { Write-Rig "  $($Rig.Name) not ready after $TimeoutSeconds s"; return -1 }
        Start-Sleep -Milliseconds 50
    }
    return [int]$watch.ElapsedMilliseconds
}

function Start-RigBare {
    param($Rig, [int]$SettleSeconds = 6)
    Remove-Item (Join-Path $Rig.Profile 'running') -Force -ErrorAction SilentlyContinue
    $Rig.Process = Start-Process $Rig.Exe -WorkingDirectory $Rig.Dir -PassThru
    Start-Sleep -Seconds $SettleSeconds
    return (-not $Rig.Process.HasExited)
}

function Stop-Rig {
    param($Rig, [int]$TimeoutSeconds = 40)
    $process = $Rig.Process
    if (-not $process -or $process.HasExited) { return [pscustomobject]@{ Clean = $false; ExitCode = if ($process) { $process.ExitCode } else { -1 }; Milliseconds = 0 } }
    $watch = [Diagnostics.Stopwatch]::StartNew()
    Start-Process $Rig.Exe -ArgumentList '/exit' -WorkingDirectory $Rig.Dir -Wait
    $gone = $process.WaitForExit($TimeoutSeconds * 1000)
    $elapsed = [int]$watch.ElapsedMilliseconds
    if (-not $gone) {
        Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
        Remove-Item (Join-Path $Rig.Profile 'running') -Force -ErrorAction SilentlyContinue
        return [pscustomobject]@{ Clean = $false; ExitCode = -1; Milliseconds = $elapsed }
    }
    return [pscustomobject]@{ Clean = ($process.ExitCode -eq 0); ExitCode = $process.ExitCode; Milliseconds = $elapsed }
}

function Stop-RigHard {
    param($Rig)
    if ($Rig.Process -and -not $Rig.Process.HasExited) {
        Stop-Process -Id $Rig.Process.Id -Force -ErrorAction SilentlyContinue
        [void]$Rig.Process.WaitForExit(10000)
    }
}

function Invoke-Driver {
    param($Rig, [string]$Verb, [string[]]$Arguments = @(), [int]$TimeoutSeconds = 30)
    $Rig.Counter++
    $name = '{0:D6}' -f $Rig.Counter
    $partial = Join-Path $Rig.Driver "$name.new"
    $command = Join-Path $Rig.Driver "$name.cmd"
    $result = Join-Path $Rig.Driver "$name.out"
    $text = (@($Verb) + $Arguments) -join "`n"
    [IO.File]::WriteAllText($partial, $text, (New-Object Text.UTF8Encoding $false))
    [IO.File]::Move($partial, $command)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while (-not (Test-Path $result)) {
        if ($watch.Elapsed.TotalSeconds -gt $TimeoutSeconds) { throw "driver in $($Rig.Name) did not answer '$Verb' within $TimeoutSeconds s" }
        if ($Rig.Process -and $Rig.Process.HasExited) { throw "$($Rig.Name) exited while '$Verb' was waiting" }
        Start-Sleep -Milliseconds 30
    }
    $lines = @([IO.File]::ReadAllText($result, [Text.Encoding]::UTF8) -split "`n" | Where-Object { $_ -ne '' })
    Remove-Item $result -Force -ErrorAction SilentlyContinue
    if ($lines.Count -eq 0) { throw "driver in $($Rig.Name) gave an empty answer to '$Verb'" }
    $head = $lines[0] -split "`t"
    if ($head[0] -ne 'ok') { throw "driver in $($Rig.Name) refused '$Verb': $($lines[0])" }
    if ($lines.Count -eq 1) { return ,@() }
    return ,@($lines[1..($lines.Count - 1)])
}

function Get-RigCrashReports {
    param($Rig)
    $folder = Join-Path $Rig.Profile 'crash reports'
    if (-not (Test-Path $folder)) { return ,@() }
    return ,@(Get-ChildItem $folder -File | Where-Object { $_.Extension -eq '.txt' })
}

function Get-RigWindows {
    param($Rig)
    if (-not $Rig.Process -or $Rig.Process.HasExited) { return ,@() }
    $Rig.Process.Refresh()
    return ,@(Get-Process -Id $Rig.Process.Id -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle } | ForEach-Object { $_.MainWindowTitle })
}

Export-ModuleMember -Function *

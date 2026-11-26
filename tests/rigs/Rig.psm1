Set-StrictMode -Version 2

$script:logFile = $null
$script:detailFile = $null
$script:failures = 0
$script:sevenZip = 'C:\Program Files\7-Zip\7z.exe'

$script:windowCode = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public static class RigWindows {
    delegate bool EnumProc(IntPtr window, IntPtr parameter);

    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc callback, IntPtr parameter);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, EnumProc callback, IntPtr parameter);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr window, StringBuilder text, int capacity);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr window, StringBuilder text, int capacity);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] static extern bool IsWindowEnabled(IntPtr window);
    [DllImport("user32.dll")] static extern int GetDlgCtrlID(IntPtr window);
    [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr window, uint message, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr window, uint message, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr window, out Rect rect);

    [StructLayout(LayoutKind.Sequential)]
    public struct Rect { public int Left, Top, Right, Bottom; }

    static string Text(IntPtr window) {
        var text = new StringBuilder(512);
        GetWindowText(window, text, text.Capacity);
        return text.ToString();
    }

    static string Class(IntPtr window) {
        var text = new StringBuilder(256);
        GetClassName(window, text, text.Capacity);
        return text.ToString();
    }

    public static List<IntPtr> TopLevel(uint process) {
        var found = new List<IntPtr>();
        EnumWindows((window, parameter) => {
            uint owner;
            GetWindowThreadProcessId(window, out owner);
            if (owner == process && IsWindowVisible(window)) found.Add(window);
            return true;
        }, IntPtr.Zero);
        return found;
    }

    static List<IntPtr> Children(IntPtr parent) {
        var found = new List<IntPtr>();
        EnumChildWindows(parent, (window, parameter) => { found.Add(window); return true; }, IntPtr.Zero);
        return found;
    }

    public static List<string> Describe(uint process, bool withChildren) {
        var lines = new List<string>();
        foreach (var window in TopLevel(process)) {
            Rect rect;
            GetWindowRect(window, out rect);
            lines.Add(string.Format("window {0:X} class={1} title=[{2}] rect={3},{4},{5},{6}", window.ToInt64(), Class(window), Text(window), rect.Left, rect.Top, rect.Right, rect.Bottom));
            if (!withChildren) continue;
            foreach (var child in Children(window)) {
                if (!IsWindowVisible(child)) continue;
                var text = Text(child);
                if (text.Length == 0) continue;
                lines.Add(string.Format("    child {0:X} class={1} id={2} enabled={3} text=[{4}]", child.ToInt64(), Class(child), GetDlgCtrlID(child), IsWindowEnabled(child) ? 1 : 0, text.Replace("\r", " ").Replace("\n", " ")));
            }
        }
        return lines;
    }

    public static IntPtr FindWindow(uint process, string titlePart) {
        foreach (var window in TopLevel(process)) {
            if (Text(window).IndexOf(titlePart, StringComparison.OrdinalIgnoreCase) >= 0) return window;
        }
        return IntPtr.Zero;
    }

    public static IntPtr FindChild(IntPtr parent, string className, string text) {
        foreach (var child in Children(parent)) {
            if (!IsWindowVisible(child)) continue;
            if (className.Length > 0 && !string.Equals(Class(child), className, StringComparison.OrdinalIgnoreCase)) continue;
            if (string.Equals(Text(child).Replace("&", ""), text, StringComparison.OrdinalIgnoreCase)) return child;
        }
        return IntPtr.Zero;
    }

    public static bool ClickButton(uint process, string titlePart, string buttonText) {
        var window = FindWindow(process, titlePart);
        if (window == IntPtr.Zero) return false;
        var button = FindChild(window, "Button", buttonText);
        if (button == IntPtr.Zero || !IsWindowEnabled(button)) return false;
        PostMessage(button, 0x00F5, IntPtr.Zero, IntPtr.Zero);
        return true;
    }

    public static bool CloseWindow(uint process, string titlePart) {
        var window = FindWindow(process, titlePart);
        if (window == IntPtr.Zero) return false;
        PostMessage(window, 0x0010, IntPtr.Zero, IntPtr.Zero);
        return true;
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessage(IntPtr window, uint message, IntPtr w, string l);

    public static IntPtr FindControl(uint process, string titlePart, int id) {
        var window = FindWindow(process, titlePart);
        if (window == IntPtr.Zero) return IntPtr.Zero;
        foreach (var child in Children(window)) {
            if (GetDlgCtrlID(child) == id && IsWindowVisible(child)) return child;
        }
        return IntPtr.Zero;
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessage(IntPtr window, uint message, IntPtr w, StringBuilder l);

    public static string ControlText(uint process, string titlePart, int id) {
        var control = FindControl(process, titlePart, id);
        if (control == IntPtr.Zero) return null;
        var text = new StringBuilder(1024);
        SendMessage(control, 0x000D, new IntPtr(text.Capacity), text);
        return text.ToString();
    }

    public static bool SetControlText(uint process, string titlePart, int id, string text) {
        var control = FindControl(process, titlePart, id);
        if (control == IntPtr.Zero || !IsWindowEnabled(control)) return false;
        SendMessage(control, 0x000C, IntPtr.Zero, text);
        return true;
    }

    public static bool ControlEnabled(uint process, string titlePart, int id) {
        var control = FindControl(process, titlePart, id);
        return control != IntPtr.Zero && IsWindowEnabled(control);
    }

    public static int ControlChecked(uint process, string titlePart, int id) {
        var control = FindControl(process, titlePart, id);
        if (control == IntPtr.Zero) return -1;
        return (int)SendMessage(control, 0x00F0, IntPtr.Zero, IntPtr.Zero).ToInt64();
    }

    [DllImport("user32.dll")] static extern IntPtr GetParent(IntPtr window);

    public static bool SetChecked(uint process, string titlePart, int id, bool value) {
        var control = FindControl(process, titlePart, id);
        if (control == IntPtr.Zero || !IsWindowEnabled(control)) return false;
        SendMessage(control, 0x00F1, new IntPtr(value ? 1 : 0), IntPtr.Zero);
        SendMessage(GetParent(control), 0x0111, new IntPtr(id & 0xFFFF), control);
        return true;
    }

    public static bool ClickControl(uint process, string titlePart, int id) {
        var control = FindControl(process, titlePart, id);
        if (control == IntPtr.Zero || !IsWindowEnabled(control)) return false;
        SendMessage(control, 0x00F5, IntPtr.Zero, IntPtr.Zero);
        return true;
    }

    public static bool Post(uint process, string titlePart, uint message, long w, long l) {
        var window = FindWindow(process, titlePart);
        if (window == IntPtr.Zero) return false;
        return PostMessage(window, message, new IntPtr(w), new IntPtr(l));
    }

    public static int CountClass(uint process, string className) {
        int count = 0;
        foreach (var window in TopLevel(process)) {
            if (string.Equals(Class(window), className, StringComparison.OrdinalIgnoreCase)) count++;
        }
        return count;
    }

    public static bool Activate(uint process, string titlePart) {
        var window = FindWindow(process, titlePart);
        return window != IntPtr.Zero && SetForegroundWindow(window);
    }
}
'@

function Start-RigRun {
    param([string]$Out)
    New-Item -ItemType Directory -Force $Out | Out-Null
    $script:logFile = Join-Path $Out 'rig.log'
    $script:detailFile = Join-Path $Out 'rig-detail.log'
    $script:failures = 0
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    if (-not ('RigWindows' -as [type])) { Add-Type -TypeDefinition $script:windowCode }
}

function Get-RigProcessIds {
    param($Rig)
    return ,@(Get-Process foobar2000 -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path -eq $Rig.Exe } | ForEach-Object { [uint32]$_.Id })
}

function Write-RigDetail {
    param([string]$Text)
    $line = '{0} {1}' -f (Get-Date -Format 'HH:mm:ss.fff'), $Text
    [IO.File]::AppendAllText($script:detailFile, $line + "`r`n", (New-Object Text.UTF8Encoding $false))
}

function Write-RigWindows {
    param($Rig, [string]$Label)
    Write-RigDetail "windows ($Label):"
    $titles = @()
    foreach ($id in (Get-RigProcessIds $Rig)) {
        foreach ($line in [RigWindows]::Describe($id, $true)) {
            Write-RigDetail "  [$id] $line"
            if ($line -match '^window .* title=\[(.*)\] rect=') { $titles += $Matches[1] }
        }
    }
    Write-Rig "  windows ($Label): $($titles -join ' | ')"
}

function Get-RigDialogTitles {
    param($Rig)
    $titles = @()
    foreach ($id in (Get-RigProcessIds $Rig)) {
        foreach ($line in [RigWindows]::Describe($id, $false)) {
            if ($line -match '^window .* class=#32770 title=\[(.*)\] rect=') { $titles += $Matches[1] }
        }
    }
    return ,$titles
}

function Wait-RigWindow {
    param($Rig, [string]$TitlePart, [int]$TimeoutSeconds = 15)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while ($watch.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        foreach ($id in (Get-RigProcessIds $Rig)) {
            if ([RigWindows]::FindWindow($id, $TitlePart) -ne [IntPtr]::Zero) { return $id }
        }
        Start-Sleep -Milliseconds 100
    }
    return 0
}

function Invoke-RigButton {
    param($Rig, [string]$TitlePart, [string]$Button)
    foreach ($id in (Get-RigProcessIds $Rig)) {
        if ([RigWindows]::ClickButton($id, $TitlePart, $Button)) { return $true }
    }
    return $false
}

function Close-RigFirstRunDialog {
    param($Rig, [int]$TimeoutSeconds = 5)
    $title = 'Quick Appearance Setup'
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $pressed = $false
    while ($watch.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        $open = (Get-RigDialogTitles $Rig) -contains $title
        if ($pressed -and -not $open) { return $true }
        if ($open) { $pressed = (Invoke-RigButton $Rig $title 'OK') -or $pressed }
        Start-Sleep -Milliseconds 200
    }
    return $false
}

function Close-RigWindow {
    param($Rig, [string]$TitlePart)
    foreach ($id in (Get-RigProcessIds $Rig)) {
        if ([RigWindows]::CloseWindow($id, $TitlePart)) { return $true }
    }
    return $false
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

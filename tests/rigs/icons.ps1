#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$cache = Join-Path $root 'cache'
$bin = Join-Path $root 'build\bin'

$probeCode = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public static class IconProbe {
    delegate bool EnumProc(IntPtr window, IntPtr parameter);
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, EnumProc callback, IntPtr parameter);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr window, StringBuilder text, int capacity);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr window, out Rect rect);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr window, int command);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern void mouse_event(uint flags, uint x, uint y, uint data, UIntPtr extra);

    public static List<string> Classes(IntPtr parent) {
        var found = new List<string>();
        EnumChildWindows(parent, (child, p) => {
            var name = new StringBuilder(256);
            GetClassName(child, name, name.Capacity);
            Rect rect;
            GetWindowRect(child, out rect);
            found.Add(child.ToInt64().ToString() + " " + name.ToString() + " " + (IsWindowVisible(child) ? "visible" : "hidden") + " " + rect.Left + "," + rect.Top + "," + rect.Right + "," + rect.Bottom);
            return true;
        }, IntPtr.Zero);
        return found;
    }

    public static IntPtr FirstVisible(IntPtr parent, string className) {
        IntPtr result = IntPtr.Zero;
        EnumChildWindows(parent, (child, p) => {
            var name = new StringBuilder(256);
            GetClassName(child, name, name.Capacity);
            if (IsWindowVisible(child) && string.Equals(name.ToString(), className, StringComparison.OrdinalIgnoreCase)) {
                result = child;
                return false;
            }
            return true;
        }, IntPtr.Zero);
        return result;
    }

    public static int[] Bounds(IntPtr window) {
        Rect rect;
        if (!GetWindowRect(window, out rect)) return new int[0];
        return new int[] { rect.Left, rect.Top, rect.Right, rect.Bottom };
    }

    public static void Front(IntPtr window) {
        ShowWindow(window, 9);
        SetForegroundWindow(window);
    }

    public static void RightClick(int x, int y) {
        SetCursorPos(x, y);
        mouse_event(0x0008, 0, 0, 0, UIntPtr.Zero);
        mouse_event(0x0010, 0, 0, 0, UIntPtr.Zero);
    }

    public static void LeftClick(int x, int y) {
        SetCursorPos(x, y);
        mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
        mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
    }
}
'@
if (-not ('IconProbe' -as [type])) { Add-Type -TypeDefinition $probeCode }

function Note($text) { Write-Rig "note: $text" }

function Get-MainWindow($rig) {
    foreach ($window in [RigWindows]::TopLevel([uint32]$rig.Process.Id)) {
        $bounds = [IconProbe]::Bounds($window)
        if ($bounds.Count -eq 4 -and ($bounds[2] - $bounds[0]) -gt 300) { return $window }
    }
    return [IntPtr]::Zero
}

function Save-Screen([string]$name) {
    Start-Sleep -Milliseconds 700
    Save-RigScreenshot (Join-Path $Out "$name.png")
}

function Close-Menu {
    [System.Windows.Forms.SendKeys]::SendWait('{ESC}')
    Start-Sleep -Milliseconds 300
}

$names = @(
    'Rock',
    'Rock [mirror]',
    'Rock [mirror+]',
    'Rock (mirror)',
    'Rock *',
    "$([char]0x25CF) Rock",
    "$([char]0x25D0) Rock",
    "$([char]0x25CB) Rock",
    "$([char]0x21C4) Rock",
    "$([char]0x270E) Rock",
    "$([char]0x2016) Rock",
    "$([char]0x2261) Rock",
    "$([char]0x2248) Rock",
    "$([char]0x266A) Rock",
    "Rock $([char]0x2713)",
    "$([char]0xD83D)$([char]0xDD17) Rock"
)

$definitions = @(
    @{ name = '1.6.20'; installer = 'foobar2000_v1.6.20.exe'; platform = 'Win32' },
    @{ name = '2.26.3-x64'; installer = 'foobar2000-x64_v2.26.3.exe'; platform = 'x64' }
)
try {
    foreach ($definition in $definitions) {
        $label = $definition.name
        $rig = New-Rig -Root (Join-Path $root 'rigs') -Name "icons-$label" -Installer (Join-Path $cache $definition.installer) -Platform $definition.platform
        Add-RigComponent $rig (Join-Path $bin "$($definition.platform)\foo_unison_testdriver.dll")
        try {
            Assert-Rig ((Start-Rig $rig) -ge 0) "$label started"
            Assert-Rig (Close-RigFirstRunDialog $rig) "${label}: closed the first-run appearance dialog"
            $first = -1
            foreach ($name in $names) {
                $index = [int](Invoke-Driver $rig 'create' @($name))[0]
                if ($first -lt 0) { $first = $index }
                [void](Invoke-Driver $rig 'additems' @("$index", 'end', "0`tfile://C:\Icons\$index-1.flac", "0`tfile://C:\Icons\$index-2.flac"))
            }
            $lines = Invoke-Driver $rig 'list'
            foreach ($line in $lines) { Note "${label}: $($line -replace "`t", ' | ')" }
            [void](Invoke-Driver $rig 'activate' @("$first"))
            $main = Get-MainWindow $rig
            Assert-Rig ($main -ne [IntPtr]::Zero) "${label}: found the main window"
            [IconProbe]::Front($main)
            Save-Screen "$label-1-names"
            foreach ($entry in [IconProbe]::Classes($main)) { Note "${label} child: $entry" }

            $locked = $first + 1
            $answer = (Invoke-Driver $rig 'probelock' @("$locked", 'Unison mirror'))[0]
            Note "${label}: named lock on playlist ${locked}: $answer"
            [void](Invoke-Driver $rig 'activate' @("$locked"))
            [IconProbe]::Front($main)
            Save-Screen "$label-2-locked"

            $bounds = [IconProbe]::Bounds($main)
            foreach ($target in @(@('tab-default', 45, 90), @('tab-locked', 190, 90), @('track', 300, 135))) {
                [IconProbe]::Front($main)
                [IconProbe]::LeftClick($bounds[0] + $target[1], $bounds[1] + $target[2])
                Start-Sleep -Milliseconds 400
                [IconProbe]::RightClick($bounds[0] + $target[1], $bounds[1] + $target[2])
                Save-Screen "$label-3-menu-$($target[0])"
                Close-Menu
                $calls = Invoke-Driver $rig 'menucalls'
                foreach ($line in $calls) { Note "${label} after the $($target[0]) menu: $($line -replace "`t", ' | ')" }
            }
            $menuNames = Invoke-Driver $rig 'menunames'
            foreach ($line in @($menuNames | Where-Object { $_ -match '(?i)playlist' })) { Note "${label} main menu command: $($line -replace "`t", ' | ')" }
            $opened = $false
            foreach ($candidate in @('Playlist Manager', 'Playlist manager')) {
                try {
                    $found = Invoke-Driver $rig 'mainmenuname' @($candidate)
                    Note "${label}: main menu command '$candidate': $($found -join ' ' -replace "`t", ' ')"
                    $opened = $true
                    break
                } catch {
                    Note "${label}: no main menu command '$candidate'"
                }
            }
            $manager = [IntPtr]::Zero
            if ($opened) {
                $deadline = (Get-Date).AddSeconds(10)
                while ((Get-Date) -lt $deadline -and $manager -eq [IntPtr]::Zero) {
                    $manager = [RigWindows]::FindWindow([uint32]$rig.Process.Id, 'Playlist Manager')
                    Start-Sleep -Milliseconds 200
                }
            }
            Assert-Rig ($manager -ne [IntPtr]::Zero) "${label}: the Playlist Manager window opened"
            if ($manager -ne [IntPtr]::Zero) {
                [IconProbe]::Front($manager)
                Save-Screen "$label-4-playlist-manager"
                foreach ($entry in [IconProbe]::Classes($manager)) { Note "${label} playlist manager child: $entry" }
                $list = [IconProbe]::FirstVisible($manager, 'SysListView32')
                if ($list -eq [IntPtr]::Zero) { $list = $manager }
                $listBounds = [IconProbe]::Bounds($list)
                Note "${label}: playlist manager list at $($listBounds -join ',')"
                [void](Invoke-Driver $rig 'menucalls')
                foreach ($row in @(1, 2)) {
                    $x = $listBounds[0] + 40
                    $y = $listBounds[1] + 28 + 18 * $row
                    [IconProbe]::Front($manager)
                    [IconProbe]::LeftClick($x, $y)
                    Start-Sleep -Milliseconds 400
                    [IconProbe]::RightClick($x, $y)
                    Save-Screen "$label-5-playlist-manager-menu-row-$row"
                    Close-Menu
                    $calls = Invoke-Driver $rig 'menucalls'
                    foreach ($line in $calls) { Note "${label} after the playlist manager menu on row ${row}: $($line -replace "`t", ' | ')" }
                }
                [void][RigWindows]::CloseWindow([uint32]$rig.Process.Id, 'Playlist Manager')
            }
            [void](Invoke-Driver $rig 'probeunlock' @("$locked"))
            $stopped = Stop-Rig $rig
            Assert-Rig $stopped.Clean "$label closed cleanly"
        } finally {
            Stop-RigHard $rig
        }
    }
} catch {
    Assert-Rig $false "icons stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
} finally {
    Complete-RigRun $Out
}

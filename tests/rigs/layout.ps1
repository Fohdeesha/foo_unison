#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [string]$Only = ''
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
using System.Threading;

public static class LayoutProbe {
    delegate bool EnumProc(IntPtr window, IntPtr parameter);
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] public struct Point { public int X, Y; }
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, EnumProc callback, IntPtr parameter);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc callback, IntPtr parameter);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr window, StringBuilder text, int capacity);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr window, StringBuilder text, int capacity);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr window, out Rect rect);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr window);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr window, int command);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint attach, uint to, bool on);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern void mouse_event(uint flags, uint x, uint y, uint data, UIntPtr extra);
    [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] static extern int GetMenuItemCount(IntPtr menu);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetMenuString(IntPtr menu, uint item, StringBuilder text, int capacity, uint flags);
    [DllImport("user32.dll")] static extern uint GetMenuState(IntPtr menu, uint item, uint flags);
    [DllImport("user32.dll")] static extern bool GetMenuItemRect(IntPtr window, IntPtr menu, uint item, out Rect rect);
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Point point);
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr window, uint flags);
    [DllImport("oleacc.dll")] static extern int AccessibleObjectFromWindow(IntPtr window, uint id, ref Guid iid, [MarshalAs(UnmanagedType.IUnknown)] out object result);

    static string ClassOf(IntPtr window) {
        var name = new StringBuilder(256);
        GetClassName(window, name, name.Capacity);
        return name.ToString();
    }

    public static List<string> Children(IntPtr parent) {
        var found = new List<string>();
        EnumChildWindows(parent, (child, p) => {
            if (!IsWindowVisible(child)) return true;
            Rect rect;
            GetWindowRect(child, out rect);
            found.Add(ClassOf(child) + " " + rect.Left + "," + rect.Top + "," + rect.Right + "," + rect.Bottom);
            return true;
        }, IntPtr.Zero);
        return found;
    }

    public static IntPtr Child(IntPtr parent, string className) {
        IntPtr result = IntPtr.Zero;
        EnumChildWindows(parent, (child, p) => {
            if (IsWindowVisible(child) && ClassOf(child) == className) { result = child; return false; }
            return true;
        }, IntPtr.Zero);
        return result;
    }

    public static List<IntPtr> ChildrenOf(IntPtr parent, string className) {
        var result = new List<IntPtr>();
        EnumChildWindows(parent, (child, p) => {
            if (IsWindowVisible(child) && ClassOf(child) == className) result.Add(child);
            return true;
        }, IntPtr.Zero);
        return result;
    }

    public static int[] Bounds(IntPtr window) {
        Rect rect;
        if (!GetWindowRect(window, out rect)) return new int[0];
        return new int[] { rect.Left, rect.Top, rect.Right, rect.Bottom };
    }

    public static bool Front(IntPtr window) {
        ShowWindow(window, 9);
        uint ignored;
        uint mine = GetCurrentThreadId();
        uint theirs = GetWindowThreadProcessId(GetForegroundWindow(), out ignored);
        AttachThreadInput(mine, theirs, true);
        BringWindowToTop(window);
        SetForegroundWindow(window);
        AttachThreadInput(mine, theirs, false);
        Thread.Sleep(150);
        return GetForegroundWindow() == window;
    }

    public static bool PointIn(IntPtr window, int x, int y) {
        IntPtr found = WindowFromPoint(new Point { X = x, Y = y });
        return found != IntPtr.Zero && GetAncestor(found, 2) == window;
    }

    public static void Click(int x, int y, bool right) {
        SetCursorPos(x, y);
        Thread.Sleep(80);
        mouse_event(right ? 0x0008u : 0x0002u, 0, 0, 0, UIntPtr.Zero);
        Thread.Sleep(60);
        mouse_event(right ? 0x0010u : 0x0004u, 0, 0, 0, UIntPtr.Zero);
    }

    public static List<string> Menus() {
        var lines = new List<string>();
        EnumWindows((window, p) => {
            if (!IsWindowVisible(window) || ClassOf(window) != "#32768") return true;
            IntPtr menu = SendMessage(window, 0x01E1, IntPtr.Zero, IntPtr.Zero);
            if (menu == IntPtr.Zero) return true;
            int count = GetMenuItemCount(menu);
            for (int i = 0; i < count; i++) {
                var text = new StringBuilder(256);
                GetMenuString(menu, (uint)i, text, text.Capacity, 0x400);
                uint state = GetMenuState(menu, (uint)i, 0x400);
                lines.Add(i + ": [" + text.ToString().Replace("\t", " <tab> ") + "]" + ((state & 0x3) != 0 ? " greyed" : "") + ((state & 0x8) != 0 ? " checked" : "") + ((state & 0x10) != 0 ? " submenu" : ""));
            }
            return true;
        }, IntPtr.Zero);
        return lines;
    }

    public static bool ClickMenuItem(string wanted) {
        bool clicked = false;
        EnumWindows((window, p) => {
            if (clicked || !IsWindowVisible(window) || ClassOf(window) != "#32768") return true;
            IntPtr menu = SendMessage(window, 0x01E1, IntPtr.Zero, IntPtr.Zero);
            if (menu == IntPtr.Zero) return true;
            int count = GetMenuItemCount(menu);
            for (int i = 0; i < count; i++) {
                var text = new StringBuilder(256);
                GetMenuString(menu, (uint)i, text, text.Capacity, 0x400);
                string label = text.ToString().Split('\t')[0].Replace("&", "");
                if (label != wanted) continue;
                Rect rect;
                if (!GetMenuItemRect(IntPtr.Zero, menu, (uint)i, out rect)) return true;
                Click((rect.Left + rect.Right) / 2, (rect.Top + rect.Bottom) / 2, false);
                clicked = true;
                return false;
            }
            return true;
        }, IntPtr.Zero);
        return clicked;
    }

    public static int HeaderCount(IntPtr header) {
        return (int)SendMessage(header, 0x1200, IntPtr.Zero, IntPtr.Zero);
    }

    public static List<string> Rows(IntPtr list) {
        var rows = new List<string>();
        Guid iid = new Guid("618736E0-3C3D-11CF-810C-00AA00389B71");
        object found;
        if (AccessibleObjectFromWindow(list, 0xFFFFFFFC, ref iid, out found) != 0 || found == null) return rows;
        var accessible = (Accessibility.IAccessible)found;
        int count = accessible.accChildCount;
        for (int i = 1; i <= count; ++i) {
            string name = "", description = "";
            try { name = accessible.get_accName(i) ?? ""; } catch { }
            try { description = accessible.get_accDescription(i) ?? ""; } catch { }
            rows.Add(name + " | " + description);
        }
        return rows;
    }

    public static List<IntPtr> TopLevel(uint process) {
        var found = new List<IntPtr>();
        EnumWindows((window, p) => {
            uint owner;
            GetWindowThreadProcessId(window, out owner);
            if (owner == process && IsWindowVisible(window)) found.Add(window);
            return true;
        }, IntPtr.Zero);
        return found;
    }

    public static string Title(IntPtr window) {
        var text = new StringBuilder(512);
        GetWindowText(window, text, text.Capacity);
        return text.ToString();
    }
}
'@
if (-not ('LayoutProbe' -as [type])) { Add-Type -TypeDefinition $probeCode -ReferencedAssemblies 'Accessibility', 'System.Windows.Forms' }
Add-Type -AssemblyName System.Windows.Forms

function Note($text) { Write-Rig "note: $text" }

function Save-Screen([string]$name) {
    Start-Sleep -Milliseconds 600
    Save-RigScreenshot (Join-Path $Out "$name.png")
}

function Get-MainWindow($rig) {
    foreach ($window in [LayoutProbe]::TopLevel([uint32]$rig.Process.Id)) {
        $bounds = [LayoutProbe]::Bounds($window)
        if ($bounds.Count -eq 4 -and ($bounds[2] - $bounds[0]) -gt 500 -and ([LayoutProbe]::Title($window)) -like 'foobar2000*') { return $window }
    }
    return [IntPtr]::Zero
}

function Get-State($rig) {
    $lines = Invoke-Driver $rig 'list'
    return (@($lines | Where-Object { $_.StartsWith("P`t") } | ForEach-Object { $p = $_ -split "`t"; "$($p[2])[$($p[3])$(if ($p[4] -ne '-') { ' ' + $p[4] })]" }) -join ' | ')
}

function Show-Menus([string]$label, [string]$what) {
    Start-Sleep -Milliseconds 500
    foreach ($line in [LayoutProbe]::Menus()) { Note "$label $what menu item $line" }
}

function Close-Menus {
    for ($i = 0; $i -lt 3 -and [LayoutProbe]::Menus().Count -gt 0; $i++) {
        [System.Windows.Forms.SendKeys]::SendWait('{ESC}')
        Start-Sleep -Milliseconds 300
    }
}

function Send-Keys($main, [string]$keys) {
    [void][LayoutProbe]::Front($main)
    [System.Windows.Forms.SendKeys]::SendWait($keys)
    Start-Sleep -Milliseconds 600
}

function Get-Element($main, [string]$class) {
    if ($class -ne 'builtin') { return [LayoutProbe]::Child($main, $class) }
    foreach ($candidate in @('{4B94B650-C2D8-40de-A0AD-E8FADF62D56C}', 'libPPUI:CListControl')) {
        foreach ($found in [LayoutProbe]::ChildrenOf($main, $candidate)) {
            $header = [LayoutProbe]::Child($found, 'SysHeader32')
            if ($header -ne [IntPtr]::Zero -and [LayoutProbe]::HeaderCount($header) -le 4) { return $found }
        }
    }
    return [IntPtr]::Zero
}

function Get-FirstRow($element) {
    $header = [LayoutProbe]::Child($element, 'SysHeader32')
    if ($header -eq [IntPtr]::Zero) { return $null }
    $bounds = [LayoutProbe]::Bounds($header)
    return @(($bounds[0] + 40), ($bounds[3] + 10), $header)
}

$definitions = @(
    @{ name = '1.6.20'; installer = 'foobar2000_v1.6.20.exe'; platform = 'Win32' },
    @{ name = '2.26.3-x64'; installer = 'foobar2000-x64_v2.26.3.exe'; platform = 'x64' },
    @{ name = '2.26.3-x86'; installer = 'foobar2000_v2.26.3.exe'; platform = 'Win32' }
)
if ($Only) { $definitions = @($definitions | Where-Object { $_.name -eq $Only }) }

$kinds = @(
    @{ kind = 'builtin'; element = 'Playlist Manager'; menu = 'Playlist Manager'; class = 'builtin' },
    @{ kind = 'unison'; element = 'Unison Playlist Manager'; menu = 'Unison Playlist Manager'; class = '{C604665B-6BA2-4176-8361-4833B1554E34}' }
)

try {
    foreach ($definition in $definitions) {
        foreach ($kind in $kinds) {
            $label = "$($definition.name)-$($kind.kind)"
            Write-Rig "---- $label"
            $rig = New-Rig -Root (Join-Path $root 'rigs') -Name "layout-$label" -Installer (Join-Path $cache $definition.installer) -Platform $definition.platform
            Add-RigComponent $rig (Join-Path $bin "$($definition.platform)\foo_unison_testdriver.dll")
            if ($kind.kind -eq 'unison') { Add-RigComponent $rig (Join-Path $bin "$($definition.platform)\foo_unison.dll") }
            try {
                Assert-Rig ((Start-Rig $rig) -ge 0) "$label started"
                Assert-Rig (Close-RigFirstRunDialog $rig) "${label}: closed the first-run appearance dialog"
                foreach ($name in @('Alpha', 'Beta', 'Gamma')) { [void](Invoke-Driver $rig 'create' @($name)) }
                $elementLines = Invoke-Driver $rig 'elements'
                $elements = @($elementLines | Where-Object { $_.StartsWith("E`t") } | ForEach-Object { $p = $_ -split "`t"; [pscustomobject]@{ Guid = $p[1]; Name = $p[2] } })
                Note "${label}: UI elements: $(($elements | ForEach-Object { $_.Name }) -join ', ')"
                $element = @($elements | Where-Object { $_.Name -ceq $kind.element })
                Assert-Rig ($element.Count -eq 1) "${label}: the element '$($kind.element)' is offered"
                if ($element.Count -ne 1) { continue }
                Note "${label}: element guid $($element[0].Guid)"
                [void](Invoke-Driver $rig 'copyelement' @($element[0].Guid))
                $menuLines = Invoke-Driver $rig 'menunames'
                $layoutCommands = @($menuLines | Where-Object { $_ -match '(?i)layout' })
                foreach ($line in $layoutCommands) { Note "${label}: main menu command $($line -replace "`t", ' | ')" }
                [void](Invoke-Driver $rig 'mainmenuname' @('Enable layout editing mode'))
                Start-Sleep -Seconds 1
                if ([RigWindows]::FindWindow([uint32]$rig.Process.Id, 'Layout Editing Mode') -ne [IntPtr]::Zero) { Note "${label}: the Layout Editing Mode notice closed: $(Invoke-RigButton $rig 'Layout Editing Mode' 'OK')"; Start-Sleep -Milliseconds 500 }
                if ([RigWindows]::FindWindow([uint32]$rig.Process.Id, 'Layout Editing Mode') -ne [IntPtr]::Zero) { [void][RigWindows]::CloseWindow([uint32]$rig.Process.Id, 'Layout Editing Mode'); Start-Sleep -Milliseconds 500 }
                $main = Get-MainWindow $rig
                Assert-Rig ($main -ne [IntPtr]::Zero) "${label}: found the main window"
                $bounds = [LayoutProbe]::Bounds($main)
                $x = [int]($bounds[0] + ($bounds[2] - $bounds[0]) * 0.6)
                $y = [int]($bounds[1] + ($bounds[3] - $bounds[1]) * 0.6)
                [void][LayoutProbe]::Front($main)
                [LayoutProbe]::Click($x, $y, $true)
                Show-Menus $label 'layout editing, right-click on the playlist view'
                Save-Screen "$label-1-editing-menu"
                $pasted = [LayoutProbe]::ClickMenuItem('Paste UI Element')
                Assert-Rig $pasted "${label}: Paste chosen in layout editing mode"
                if (-not $pasted) { Close-Menus }
                Start-Sleep -Seconds 1
                [void](Invoke-Driver $rig 'mainmenuname' @('Enable layout editing mode'))
                Start-Sleep -Seconds 1
                $panel = Get-Element $main $kind.class
                Assert-Rig ($panel -ne [IntPtr]::Zero) "${label}: the element is in the main window"
                [void][LayoutProbe]::Front($main)
                Save-Screen "$label-2-in-layout"
                foreach ($entry in [LayoutProbe]::Children($main)) { Note "${label} main window child: $entry" }
                if ($panel -eq [IntPtr]::Zero) { continue }
                $list = [LayoutProbe]::Child($panel, 'libPPUI:CListControl')
                if ($list -ne [IntPtr]::Zero) { foreach ($row in [LayoutProbe]::Rows($list)) { Note "${label} row: $row" } }

                Write-Rig "---- $label, the View menu command while the element is in the layout"
                $before = @([LayoutProbe]::TopLevel([uint32]$rig.Process.Id)).Count
                [void](Invoke-Driver $rig 'mainmenuname' @($kind.menu))
                Start-Sleep -Milliseconds 300
                Save-Screen "$label-3-view-command"
                Start-Sleep -Seconds 1
                $windows = @([LayoutProbe]::TopLevel([uint32]$rig.Process.Id) | ForEach-Object { [LayoutProbe]::Title($_) })
                Note "${label}: after the View command: $($windows.Count) windows ($before before): $($windows -join ' / ')"
                $popup = [RigWindows]::FindWindow([uint32]$rig.Process.Id, $kind.menu)
                Note "${label}: a separate '$($kind.menu)' window: $(if ($popup -ne [IntPtr]::Zero) { 'opened' } else { 'none' })"
                if ($popup -ne [IntPtr]::Zero) { [void][RigWindows]::CloseWindow([uint32]$rig.Process.Id, $kind.menu); Start-Sleep -Milliseconds 400 }

                Write-Rig "---- $label, keys in the layout"
                $first = Get-FirstRow $panel
                Assert-Rig ($null -ne $first) "${label}: the element has a header"
                if ($null -eq $first) { continue }
                [void][LayoutProbe]::Front($main)
                [LayoutProbe]::Click($first[0], $first[1] + 19, $false)
                Start-Sleep -Milliseconds 400
                Note "${label}: after clicking the second row: $(Get-State $rig)"
                Send-Keys $main '^n'
                $edit = [LayoutProbe]::Child($panel, 'Edit')
                Note "${label}: after Ctrl+N: $(if ($edit -ne [IntPtr]::Zero) { 'an edit box is open' } else { 'no edit box' }); $(Get-State $rig)"
                Send-Keys $main '{ESC}'
                Send-Keys $main '{F2}'
                $edit = [LayoutProbe]::Child($panel, 'Edit')
                Note "${label}: after F2: $(if ($edit -ne [IntPtr]::Zero) { 'an edit box is open' } else { 'no edit box' })"
                Send-Keys $main '{ESC}'
                Send-Keys $main '{HOME}{ENTER}'
                Note "${label}: after Home, Enter: $(Get-State $rig)"
                Send-Keys $main '{DEL}'
                Note "${label}: after Del: $(Get-State $rig)"

                Write-Rig "---- $label, a column turned on, then a restart"
                $front = [LayoutProbe]::Front($main)
                $headerBounds = [LayoutProbe]::Bounds($first[2])
                Note "${label}: header at $($headerBounds -join ','), main window in front $front, point on it $([LayoutProbe]::PointIn($main, $headerBounds[0] + 30, $headerBounds[1] + 8))"
                [LayoutProbe]::Click($headerBounds[0] + 30, $headerBounds[1] + 8, $true)
                Start-Sleep -Milliseconds 500
                Save-Screen "$label-3b-header-menu"
                Show-Menus $label 'header'
                $opened = [LayoutProbe]::ClickMenuItem('Columns')
                Start-Sleep -Milliseconds 500
                Show-Menus $label 'header, Columns'
                $chosen = [LayoutProbe]::ClickMenuItem('Duration')
                Close-Menus
                Start-Sleep -Milliseconds 500
                $columns = [LayoutProbe]::HeaderCount([LayoutProbe]::Child($panel, 'SysHeader32'))
                Note "${label}: Columns opened $opened, Duration chosen $chosen, columns now $columns"
                $stopped = Stop-Rig $rig
                Assert-Rig $stopped.Clean "$label closed cleanly"
                Assert-Rig ((Start-Rig $rig) -ge 0) "$label started again"
                Start-Sleep -Seconds 2
                $main = Get-MainWindow $rig
                $panel = Get-Element $main $kind.class
                Assert-Rig ($panel -ne [IntPtr]::Zero) "${label}: the element is still in the layout after the restart"
                if ($panel -ne [IntPtr]::Zero) {
                    $after = [LayoutProbe]::HeaderCount([LayoutProbe]::Child($panel, 'SysHeader32'))
                    Note "${label}: columns after the restart: $after"
                    Assert-Rig ($after -eq $columns) "${label}: the column choice was kept in the layout ($after of $columns)"
                }
                [void][LayoutProbe]::Front($main)
                Save-Screen "$label-4-after-restart"
                $stopped = Stop-Rig $rig
                Assert-Rig $stopped.Clean "$label closed cleanly after the restart"
                Assert-Rig ((Get-RigCrashReports $rig).Count -eq 0) "${label}: no crash report"
            } finally {
                Close-Menus
                Stop-RigHard $rig
            }
        }
    }
} catch {
    Assert-Rig $false "layout stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'layout-stopped.png')
} finally {
    Complete-RigRun $Out
}

#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out,
    [string]$Only = '',
    [string]$Target = 'both'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

Add-Type -AssemblyName System.Windows.Forms, System.Drawing

$cache = Join-Path $root 'cache'
$bin = Join-Path $root 'build\bin'
$music = Join-Path $root 'manager-music'

$probeCode = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public static class ManagerProbe {
    delegate bool EnumProc(IntPtr window, IntPtr parameter);
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] public struct Point { public int X, Y; }
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc callback, IntPtr parameter);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, EnumProc callback, IntPtr parameter);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr window, StringBuilder text, int capacity);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr window, StringBuilder text, int capacity);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr window, out Rect rect);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr window);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr window, int command);
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint attach, uint to, bool on);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Point point);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern void mouse_event(uint flags, uint x, uint y, uint data, UIntPtr extra);
    [DllImport("user32.dll")] static extern int GetSystemMetrics(int index);
    [StructLayout(LayoutKind.Sequential)] struct GuiInfo { public int Size; public int Flags; public IntPtr Active, Focus, Capture, MenuOwner, MoveSize, Caret; public Rect CaretRect; }
    [DllImport("user32.dll")] static extern bool GetGUIThreadInfo(uint thread, ref GuiInfo info);
    public static string Under(int x, int y) {
        IntPtr w = WindowFromPoint(new Point { X = x, Y = y });
        uint owner; GetWindowThreadProcessId(w, out owner);
        string text = ClassOf(w) + " of process " + owner;
        uint ignored;
        uint thread = GetWindowThreadProcessId(Window, out ignored);
        var info = new GuiInfo(); info.Size = Marshal.SizeOf(typeof(GuiInfo));
        if (thread != 0 && GetGUIThreadInfo(thread, ref info)) text += ", foobar2000 capture " + (info.Capture == IntPtr.Zero ? "none" : ClassOf(info.Capture)) + ", flags " + info.Flags;
        return text;
    }
    public static void Hover(int x, int y) {
        MoveTo(x - 30, y + 25); Thread.Sleep(200);
        MoveTo(x - 10, y); Thread.Sleep(100);
        MoveTo(x, y);
    }

    static void MoveTo(int x, int y) {
        int width = GetSystemMetrics(0), height = GetSystemMetrics(1);
        SetCursorPos(x, y);
        mouse_event(0x8001, (uint)((x * 65535 + width / 2) / (width - 1)), (uint)((y * 65535 + height / 2) / (height - 1)), 0, UIntPtr.Zero);
    }
    [DllImport("user32.dll")] static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr window, uint message, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern int GetMenuItemCount(IntPtr menu);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetMenuString(IntPtr menu, uint item, StringBuilder text, int capacity, uint flags);
    [DllImport("user32.dll")] static extern uint GetMenuState(IntPtr menu, uint item, uint flags);
    [DllImport("user32.dll")] static extern bool MoveWindow(IntPtr window, int x, int y, int width, int height, bool repaint);
    [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(uint access, bool inherit, uint id);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);
    [DllImport("kernel32.dll")] static extern IntPtr VirtualAllocEx(IntPtr process, IntPtr address, UIntPtr size, uint type, uint protect);
    [DllImport("kernel32.dll")] static extern bool VirtualFreeEx(IntPtr process, IntPtr address, UIntPtr size, uint type);
    [DllImport("kernel32.dll")] static extern bool WriteProcessMemory(IntPtr process, IntPtr address, byte[] buffer, UIntPtr size, out UIntPtr written);
    [DllImport("kernel32.dll")] static extern bool ReadProcessMemory(IntPtr process, IntPtr address, byte[] buffer, UIntPtr size, out UIntPtr read);
    [DllImport("kernel32.dll")] static extern bool IsWow64Process(IntPtr process, out bool wow64);

    public static uint Target;

    static string ClassOf(IntPtr window) { var text = new StringBuilder(256); GetClassName(window, text, text.Capacity); return text.ToString(); }
    static string TextOf(IntPtr window) { var text = new StringBuilder(512); GetWindowText(window, text, text.Capacity); return text.ToString(); }
    static uint OwnerOf(IntPtr window) { uint owner; GetWindowThreadProcessId(window, out owner); return owner; }

    public static IntPtr FindTop(uint process, string titlePart) {
        IntPtr found = IntPtr.Zero;
        EnumWindows((window, p) => {
            if (OwnerOf(window) == process && IsWindowVisible(window) && string.Equals(TextOf(window), titlePart, StringComparison.Ordinal)) { found = window; return false; }
            return true;
        }, IntPtr.Zero);
        return found;
    }

    public static IntPtr FindChild(IntPtr parent, string className) {
        IntPtr found = IntPtr.Zero;
        EnumChildWindows(parent, (window, p) => {
            if (IsWindowVisible(window) && ClassOf(window) == className) { found = window; return false; }
            return true;
        }, IntPtr.Zero);
        return found;
    }

    public static List<string> Children(IntPtr parent) {
        var lines = new List<string>();
        EnumChildWindows(parent, (window, p) => { Rect r; GetWindowRect(window, out r); lines.Add(string.Format("{0} [{1}] {2} {3},{4},{5},{6}", ClassOf(window), TextOf(window), IsWindowVisible(window) ? "visible" : "hidden", r.Left, r.Top, r.Right, r.Bottom)); return true; }, IntPtr.Zero);
        return lines;
    }

    public static List<string> TopWindows(uint process) {
        var lines = new List<string>();
        EnumWindows((window, p) => {
            if (OwnerOf(window) == process && IsWindowVisible(window)) { Rect r; GetWindowRect(window, out r); lines.Add(string.Format("class={0} title=[{1}] {2},{3},{4},{5}", ClassOf(window), TextOf(window), r.Left, r.Top, r.Right, r.Bottom)); }
            return true;
        }, IntPtr.Zero);
        return lines;
    }

    public static int[] Bounds(IntPtr window) { Rect r; if (!GetWindowRect(window, out r)) return new int[0]; return new int[] { r.Left, r.Top, r.Right, r.Bottom }; }
    public static void Move(IntPtr window, int x, int y, int width, int height) { MoveWindow(window, x, y, width, height, true); }

    public static string Foreground() { IntPtr w = GetForegroundWindow(); return string.Format("{0} [{1}] pid {2}", ClassOf(w), TextOf(w), OwnerOf(w)); }
    public static IntPtr Window;
    public static bool TargetInFront() { IntPtr w = GetForegroundWindow(); return Window != IntPtr.Zero ? w == Window : OwnerOf(w) == Target; }

    public static bool Front(IntPtr window) {
        ShowWindow(window, 9);
        uint mine = GetCurrentThreadId();
        uint ignored;
        uint theirs = GetWindowThreadProcessId(GetForegroundWindow(), out ignored);
        AttachThreadInput(mine, theirs, true);
        BringWindowToTop(window);
        SetForegroundWindow(window);
        AttachThreadInput(mine, theirs, false);
        Thread.Sleep(150);
        return TargetInFront();
    }

    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr window, uint flags);
    public static bool PointIsTarget(int x, int y) {
        IntPtr w = WindowFromPoint(new Point { X = x, Y = y });
        if (w == IntPtr.Zero || OwnerOf(w) != Target) return false;
        return Window == IntPtr.Zero || GetAncestor(w, 2) == Window;
    }

    static void Press(uint down, uint up) { mouse_event(down, 0, 0, 0, UIntPtr.Zero); mouse_event(up, 0, 0, 0, UIntPtr.Zero); }

    public static bool Click(int x, int y) { if (!PointIsTarget(x, y) || !TargetInFront()) return false; SetCursorPos(x, y); Thread.Sleep(60); Press(0x0002, 0x0004); return true; }
    public static bool DoubleClick(int x, int y) { if (!Click(x, y)) return false; Thread.Sleep(80); Press(0x0002, 0x0004); return true; }
    public static bool RightClick(int x, int y) { if (!PointIsTarget(x, y) || !TargetInFront()) return false; SetCursorPos(x, y); Thread.Sleep(60); Press(0x0008, 0x0010); return true; }
    public static bool MiddleClick(int x, int y) { if (!PointIsTarget(x, y) || !TargetInFront()) return false; SetCursorPos(x, y); Thread.Sleep(60); Press(0x0020, 0x0040); return true; }
    public static bool ModifiedClick(byte key, int x, int y) { if (!PointIsTarget(x, y) || !TargetInFront()) return false; keybd_event(key, 0, 0, UIntPtr.Zero); Thread.Sleep(60); SetCursorPos(x, y); Thread.Sleep(60); Press(0x0002, 0x0004); Thread.Sleep(60); keybd_event(key, 0, 2, UIntPtr.Zero); return true; }
    public static bool Drag(int x1, int y1, int x2, int y2, int steps) {
        if (!PointIsTarget(x1, y1) || !PointIsTarget(x2, y2) || !TargetInFront()) return false;
        MoveTo(x1, y1); Thread.Sleep(80);
        mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero); Thread.Sleep(200);
        MoveTo(x1, y1 + (y2 > y1 ? 3 : -3)); Thread.Sleep(80);
        MoveTo(x1, y1 + (y2 > y1 ? 8 : -8)); Thread.Sleep(400);
        for (int i = 1; i <= steps; i++) { MoveTo(x1 + (x2 - x1) * i / steps, y1 + (y2 - y1) * i / steps); Thread.Sleep(60); }
        Thread.Sleep(500);
        mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
        return true;
    }

    public static bool DragAcross(int x1, int y1, int x2, int y2, int steps) {
        if (OwnerOf(WindowFromPoint(new Point { X = x1, Y = y1 })) != Target || !PointIsTarget(x2, y2)) return false;
        MoveTo(x1, y1); Thread.Sleep(80);
        mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero); Thread.Sleep(200);
        MoveTo(x1 + 3, y1); Thread.Sleep(80);
        MoveTo(x1 + 8, y1); Thread.Sleep(400);
        for (int i = 1; i <= steps; i++) { MoveTo(x1 + (x2 - x1) * i / steps, y1 + (y2 - y1) * i / steps); Thread.Sleep(60); }
        Thread.Sleep(800);
        if (Shot != null && Shot.Length > 0) {
            try {
                var bounds = System.Windows.Forms.Screen.PrimaryScreen.Bounds;
                using (var bitmap = new System.Drawing.Bitmap(bounds.Width, bounds.Height))
                using (var graphics = System.Drawing.Graphics.FromImage(bitmap)) {
                    graphics.CopyFromScreen(bounds.Left, bounds.Top, 0, 0, bitmap.Size);
                    bitmap.Save(Shot, System.Drawing.Imaging.ImageFormat.Png);
                }
            } catch { }
        }
        mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
        return true;
    }

    public static string Shot = "";

    public static string DragFiles(string[] files, int fromX, int fromY, int toX, int toY) {
        if (!PointIsTarget(toX, toY)) return "skipped: the drop point is not over foobar2000";
        string result = "did not start";
        bool started = false;
        var finished = new ManualResetEvent(false);
        var worker = new Thread(() => {
            var form = new System.Windows.Forms.Form();
            form.StartPosition = System.Windows.Forms.FormStartPosition.Manual;
            form.Location = new System.Drawing.Point(fromX - 40, fromY - 40);
            form.Size = new System.Drawing.Size(80, 80);
            form.TopMost = true;
            form.ShowInTaskbar = false;
            form.FormBorderStyle = System.Windows.Forms.FormBorderStyle.None;
            form.BackColor = System.Drawing.Color.Orange;
            form.MouseDown += (sender, e) => {
                started = true;
                var mover = new Thread(() => {
                    Thread.Sleep(300);
                    MoveTo(fromX + 4, fromY + 4); Thread.Sleep(100);
                    MoveTo(fromX + 10, fromY + 10); Thread.Sleep(300);
                    for (int i = 1; i <= 25; i++) { MoveTo(fromX + (toX - fromX) * i / 25, fromY + (toY - fromY) * i / 25); Thread.Sleep(60); }
                    Thread.Sleep(800);
                    if (Shot != null && Shot.Length > 0) {
                        try {
                            var bounds = System.Windows.Forms.Screen.PrimaryScreen.Bounds;
                            using (var bitmap = new System.Drawing.Bitmap(bounds.Width, bounds.Height))
                            using (var graphics = System.Drawing.Graphics.FromImage(bitmap)) {
                                graphics.CopyFromScreen(bounds.Left, bounds.Top, 0, 0, bitmap.Size);
                                bitmap.Save(Shot, System.Drawing.Imaging.ImageFormat.Png);
                            }
                        } catch { }
                    }
                    mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
                });
                mover.Start();
                var data = new System.Windows.Forms.DataObject(System.Windows.Forms.DataFormats.FileDrop, files);
                var effect = form.DoDragDrop(data, System.Windows.Forms.DragDropEffects.Copy | System.Windows.Forms.DragDropEffects.Move | System.Windows.Forms.DragDropEffects.Link);
                mover.Join();
                result = "effect " + effect.ToString();
                form.Close();
            };
            form.Shown += (sender, e) => {
                form.Location = new System.Drawing.Point(fromX - 40, fromY - 40);
                form.Activate();
                var presser = new Thread(() => {
                    Thread.Sleep(400);
                    MoveTo(fromX, fromY);
                    Thread.Sleep(150);
                    result = "did not start, under the press: " + Under(fromX, fromY) + ", form at " + form.Bounds.ToString() + " visible " + form.Visible;
                    mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
                    Thread.Sleep(3000);
                    if (!started) { mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero); form.BeginInvoke(new Action(() => form.Close())); }
                });
                presser.Start();
            };
            System.Windows.Forms.Application.Run(form);
            finished.Set();
        });
        worker.SetApartmentState(ApartmentState.STA);
        worker.Start();
        if (!finished.WaitOne(20000)) { mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero); return "timed out (" + result + ")"; }
        return result;
    }

    public static List<string> OpenMenus() {
        var lines = new List<string>();
        int level = 0;
        EnumWindows((window, p) => {
            if (!IsWindowVisible(window) || ClassOf(window) != "#32768") return true;
            IntPtr menu = SendMessage(window, 0x01E1, IntPtr.Zero, IntPtr.Zero);
            if (menu == IntPtr.Zero) { lines.Add("menu window without a menu handle"); return true; }
            level++;
            Rect place; GetWindowRect(window, out place);
            lines.Add(string.Format("menu {0} at {1},{2}", level, place.Left, place.Top));
            int count = GetMenuItemCount(menu);
            for (int i = 0; i < count; i++) {
                var text = new StringBuilder(256);
                GetMenuString(menu, (uint)i, text, text.Capacity, 0x400);
                uint state = GetMenuState(menu, (uint)i, 0x400);
                var flags = new List<string>();
                if ((state & 0x800) != 0) flags.Add("separator");
                if ((state & 0x1) != 0) flags.Add("grayed");
                if ((state & 0x2) != 0) flags.Add("disabled");
                if ((state & 0x8) != 0) flags.Add("checked");
                if ((state & 0x10) != 0) flags.Add("submenu");
                if ((state & 0x1000) != 0) flags.Add("default");
                lines.Add(string.Format("{0}: [{1}] {2}", i, text.ToString().Replace("\t", " <tab> "), string.Join(",", flags)));
            }
            return true;
        }, IntPtr.Zero);
        return lines;
    }

    public static List<string> Header(IntPtr header) {
        var columns = new List<string>();
        uint id = OwnerOf(header);
        IntPtr process = OpenProcess(0x0008 | 0x0010 | 0x0020 | 0x0400, false, id);
        if (process == IntPtr.Zero) { columns.Add("cannot open the process"); return columns; }
        bool wow64; IsWow64Process(process, out wow64);
        bool small = wow64 || IntPtr.Size == 4;
        IntPtr remote = VirtualAllocEx(process, IntPtr.Zero, (UIntPtr)4096, 0x3000, 0x04);
        try {
            int count = (int)SendMessage(header, 0x1200, IntPtr.Zero, IntPtr.Zero);
            for (int i = 0; i < count; i++) {
                byte[] item = new byte[small ? 48 : 72];
                long text = remote.ToInt64() + 1024;
                BitConverter.GetBytes((uint)(0x0001 | 0x0002 | 0x0080)).CopyTo(item, 0);
                if (small) { BitConverter.GetBytes((uint)text).CopyTo(item, 8); BitConverter.GetBytes(256).CopyTo(item, 16); }
                else { BitConverter.GetBytes(text).CopyTo(item, 8); BitConverter.GetBytes(256).CopyTo(item, 24); }
                UIntPtr moved;
                WriteProcessMemory(process, remote, item, (UIntPtr)item.Length, out moved);
                WriteProcessMemory(process, (IntPtr)text, new byte[512], (UIntPtr)512, out moved);
                SendMessage(header, 0x120B, (IntPtr)i, remote);
                ReadProcessMemory(process, remote, item, (UIntPtr)item.Length, out moved);
                byte[] name = new byte[512];
                ReadProcessMemory(process, (IntPtr)text, name, (UIntPtr)512, out moved);
                string label = Encoding.Unicode.GetString(name);
                int end = label.IndexOf('\0'); if (end >= 0) label = label.Substring(0, end);
                int width = BitConverter.ToInt32(item, 4);
                int order = BitConverter.ToInt32(item, small ? 32 : 44);
                byte[] rect = new byte[16];
                WriteProcessMemory(process, remote, rect, (UIntPtr)16, out moved);
                SendMessage(header, 0x1207, (IntPtr)i, remote);
                ReadProcessMemory(process, remote, rect, (UIntPtr)16, out moved);
                columns.Add(string.Format("{0}|{1}|{2}|{3}|{4}", label, width, order, BitConverter.ToInt32(rect, 0), BitConverter.ToInt32(rect, 8)));
            }
        } finally {
            VirtualFreeEx(process, remote, UIntPtr.Zero, 0x8000);
            CloseHandle(process);
        }
        return columns;
    }
}
'@
if (-not ('ManagerProbe' -as [type])) { Add-Type -TypeDefinition $probeCode -ReferencedAssemblies System.Windows.Forms, System.Drawing }

function Note($text) { Write-Rig "note: $text" }

function Save-Screen([string]$name) {
    Start-Sleep -Milliseconds 500
    Save-RigScreenshot (Join-Path $Out "$name.png")
}

function Test-Front([string]$what) {
    if ([ManagerProbe]::TargetInFront()) { return $true }
    if ([ManagerProbe]::Front($script:manager)) { return $true }
    Note "$($script:label): $what skipped: foobar2000 is not in front ($([ManagerProbe]::Foreground()))"
    return $false
}

function Send-Keys([string]$keys, [string]$what) {
    if (-not (Test-Front $what)) { return $false }
    [System.Windows.Forms.SendKeys]::SendWait($keys)
    Start-Sleep -Milliseconds 500
    return $true
}

function Invoke-Mouse([scriptblock]$action, [string]$what) {
    if (-not (Test-Front $what)) { return $false }
    $done = & $action
    if (-not $done) { Note "$($script:label): $what skipped: the point is not over foobar2000" }
    Start-Sleep -Milliseconds 400
    return $done
}

function Get-State {
    $lines = Invoke-Driver $script:rig 'list'
    return ,@($lines | Where-Object { $_.StartsWith("P`t") } | ForEach-Object { $p = $_ -split "`t"; [pscustomobject]@{ Index = [int]$p[1]; Name = $p[2]; Count = [int]$p[3]; Flags = $p[4] } })
}

function Format-State($state) {
    return (@($state | ForEach-Object { "$($_.Name)[$($_.Count)$(if ($_.Flags -ne '-') { ' ' + $_.Flags })]" }) -join ' | ')
}

function Show-State([string]$when) {
    $state = Get-State
    Note "$($script:label) $when -> $(Format-State $state)"
    return ,$state
}

function Get-Active {
    $active = @((Get-State) | Where-Object { $_.Flags -match 'a' })
    if ($active.Count -eq 0) { return '(none)' }
    return $active[0].Name
}

function Set-Active([int]$index) {
    [void](Invoke-Driver $script:rig 'activate' @("$index"))
    Start-Sleep -Milliseconds 200
}

function Show-Menus([string]$what) {
    Start-Sleep -Milliseconds 500
    $items = [ManagerProbe]::OpenMenus()
    if ($items.Count -eq 0) { Note "$($script:label) ${what}: no menu opened" }
    foreach ($item in $items) { Note "$($script:label) ${what}: $item" }
    return ,@($items)
}

function Close-Menus {
    for ($i = 0; $i -lt 3; $i++) {
        if ([ManagerProbe]::OpenMenus().Count -eq 0) { return }
        [System.Windows.Forms.SendKeys]::SendWait('{ESC}')
        Start-Sleep -Milliseconds 250
    }
}

function Show-Others([string]$when) {
    foreach ($line in [ManagerProbe]::TopWindows([uint32]$script:rig.Process.Id)) {
        if (-not $line.Contains("title=[$($script:windowTitle)]") -and $line -notmatch 'title=\[foobar2000 v') { Note "$($script:label) window $when`: $line" }
    }
}

function Show-Edit([string]$when) {
    $edit = [ManagerProbe]::FindChild($script:manager, 'Edit')
    Note "$($script:label) $when`: $(if ($edit -ne [IntPtr]::Zero) { 'an edit box is open in the list' } else { 'no edit box' })"
    return ($edit -ne [IntPtr]::Zero)
}

function Get-RowY([int]$row) {
    return [int]($script:firstRow + $script:rowHeight * $row + $script:rowHeight / 2)
}

function Get-DropStart {
    $bounds = [ManagerProbe]::Bounds($script:manager)
    $screen = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $x = if ($bounds[2] + 160 -lt $screen.Right) { $bounds[2] + 120 } else { [Math]::Max(60, $bounds[0] - 120) }
    return @([int]$x, [int]($bounds[1] + 120))
}

function Get-EmptyY {
    return [int]($script:listBounds[3] - 30)
}

function Get-RowX {
    return [int]($script:listBounds[0] + 30)
}

function Show-Clipboard([string]$when) {
    try {
        $data = [System.Windows.Forms.Clipboard]::GetDataObject()
        if ($null -eq $data) { Note "$($script:label) clipboard $when`: empty"; return }
        Note "$($script:label) clipboard $when`: $(@($data.GetFormats()) -join ', ')"
        if ($data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) { Note "$($script:label) clipboard files $when`: $(@($data.GetData([System.Windows.Forms.DataFormats]::FileDrop)) -join ', ')" }
        if ($data.GetDataPresent([System.Windows.Forms.DataFormats]::UnicodeText)) { $t = [string]$data.GetData([System.Windows.Forms.DataFormats]::UnicodeText); Note "$($script:label) clipboard text $when`: $($t.Substring(0, [Math]::Min(300, $t.Length)) -replace "`r?`n", ' / ')" }
    } catch {
        Note "$($script:label) clipboard $when could not be read: $($_.Exception.Message)"
    }
}

function Open-Manager {
    $existing = [ManagerProbe]::FindTop([uint32]$script:rig.Process.Id, $script:windowTitle)
    if ($existing -ne [IntPtr]::Zero) { return $existing }
    [void](Invoke-Driver $script:rig 'mainmenuname' @($script:menuName))
    $deadline = (Get-Date).AddSeconds(10)
    while ((Get-Date) -lt $deadline) {
        $window = [ManagerProbe]::FindTop([uint32]$script:rig.Process.Id, $script:windowTitle)
        if ($window -ne [IntPtr]::Zero) { Start-Sleep -Milliseconds 400; return $window }
        Start-Sleep -Milliseconds 200
    }
    return [IntPtr]::Zero
}

function Read-Info([int]$index) {
    [void](Invoke-Driver $script:rig 'loadinfo' @('start', "$index", 'spawn'))
    $deadline = (Get-Date).AddSeconds(30)
    while ((Get-Date) -lt $deadline) {
        $status = Invoke-Driver $script:rig 'loadinfo' @('status')
        if (@($status | Where-Object { $_ -eq "state`tdone" }).Count -eq 1) { return (($status | Where-Object { $_ -like "loaded`t*" }) -replace "`t", ' ') }
        Start-Sleep -Milliseconds 200
    }
    return 'not finished in 30 s'
}

function Use-Manager {
    $window = [ManagerProbe]::FindTop([uint32]$script:rig.Process.Id, $script:windowTitle)
    if ($window -eq [IntPtr]::Zero) {
        Note "$($script:label): the Playlist Manager window was closed; opening it again"
        $window = Open-Manager
    }
    $script:manager = $window
    [ManagerProbe]::Window = $window
    [ManagerProbe]::Move($window, 100, 60, 560, 600)
    Start-Sleep -Milliseconds 300
    [void][ManagerProbe]::Front($window)
    Update-Geometry
}

function Close-Edit {
    if ([ManagerProbe]::FindChild($script:manager, 'Edit') -ne [IntPtr]::Zero) { [void](Send-Keys '{ESC}' 'Esc on the edit box') }
}

function Update-Geometry {
    $script:list = [ManagerProbe]::FindChild($script:manager, $script:listClass)
    $script:header = [ManagerProbe]::FindChild($script:manager, 'SysHeader32')
    $script:listBounds = [ManagerProbe]::Bounds($script:list)
    $headerBounds = [ManagerProbe]::Bounds($script:header)
    $script:firstRow = $headerBounds[3] + 1
}

function Show-Header([string]$when) {
    $columns = [ManagerProbe]::Header($script:header)
    foreach ($column in $columns) { $c = $column -split '\|'; Note "$($script:label) column $when`: [$($c[0])] width $($c[1]) order $($c[2])" }
    return ,@($columns)
}

function New-Wav([string]$path, [int]$rate, [long]$declared, [int]$written) {
    $stream = New-Object IO.FileStream($path, [IO.FileMode]::Create)
    $writer = New-Object IO.BinaryWriter($stream)
    try {
        $writer.Write([Text.Encoding]::ASCII.GetBytes('RIFF'))
        $writer.Write([uint32]([Math]::Min(36 + $declared, [uint32]::MaxValue)))
        $writer.Write([Text.Encoding]::ASCII.GetBytes('WAVEfmt '))
        $writer.Write([int]16)
        $writer.Write([int16]1)
        $writer.Write([int16]1)
        $writer.Write([int]$rate)
        $writer.Write([int]$rate)
        $writer.Write([int16]1)
        $writer.Write([int16]8)
        $writer.Write([Text.Encoding]::ASCII.GetBytes('data'))
        $writer.Write([uint32]([Math]::Min($declared, [uint32]::MaxValue - 36)))
        $writer.Write((New-Object byte[] $written))
    } finally {
        $writer.Dispose()
    }
}

function Add-Files([int]$index, [string[]]$files) {
    $items = @($files | ForEach-Object { "0`tfile://$_" })
    [void](Invoke-Driver $script:rig 'additems' (@("$index", 'end') + $items))
}

$definitions = @(
    @{ name = '1.6.20'; installer = 'foobar2000_v1.6.20.exe'; platform = 'Win32' },
    @{ name = '2.26.3-x64'; installer = 'foobar2000-x64_v2.26.3.exe'; platform = 'x64' },
    @{ name = '2.26.3-x86'; installer = 'foobar2000_v2.26.3.exe'; platform = 'Win32' }
)
if ($Only) { $definitions = @($definitions | Where-Object { $_.name -eq $Only }) }

try {
    New-Item -ItemType Directory -Force $music | Out-Null
    $wav = @{}
    foreach ($seconds in 1, 59, 3599, 3600) { $wav["s$seconds"] = Join-Path $music "s$seconds.wav"; New-Wav $wav["s$seconds"] 1000 ([long]$seconds * 1000) ($seconds * 1000) }

    $targets = if ($Target -eq 'both') { @('builtin', 'unison') } else { @($Target) }
    foreach ($definition in $definitions) {
        foreach ($kind in $targets) {
            $script:label = "$($definition.name)-$kind"
            $label = $script:label
            $script:menuName = if ($kind -eq 'unison') { 'Unison Playlist Manager' } else { 'Playlist Manager' }
            $script:windowTitle = $script:menuName
            Write-Rig "---- $label"
            [System.Windows.Forms.Clipboard]::Clear()
            $script:rig = New-Rig -Root (Join-Path $root 'rigs') -Name "manager-$label" -Installer (Join-Path $cache $definition.installer) -Platform $definition.platform
            Add-RigComponent $script:rig (Join-Path $bin "$($definition.platform)\foo_unison_testdriver.dll")
            if ($kind -eq 'unison') { Add-RigComponent $script:rig (Join-Path $bin "$($definition.platform)\foo_unison.dll") }
            try {
                Assert-Rig ((Start-Rig $script:rig) -ge 0) "$label started"
                Assert-Rig (Close-RigFirstRunDialog $script:rig) "${label}: closed the first-run appearance dialog"
                [ManagerProbe]::Target = [uint32]$script:rig.Process.Id
                [ManagerProbe]::Window = [IntPtr]::Zero

                Write-Rig '---- playlists'
                $hour = $wav['s3600']
                $plan = [ordered]@{
                    'Alpha' = @($wav['s59'], $wav['s59'], $wav['s59'])
                    'Beta' = @($wav['s3599'])
                    'Gamma' = @($hour)
                    'Delta' = @(@($hour) * 23 + @($wav['s3599']))
                    'Epsilon' = @(@($hour) * 24)
                    'Zeta' = @(@($hour) * 25 + @($wav['s59'], $wav['s1'], $wav['s1']))
                    'Eta' = @(@($hour) * 168)
                    'Theta' = @(@($hour) * 556)
                    'Iota' = @()
                    'Kappa' = @("C:\Nowhere\missing one.flac")
                    'Lambda' = @($hour, "C:\Nowhere\missing two.flac")
                    'Mu' = @()
                    'Nu' = @()
                }
                foreach ($name in $plan.Keys) {
                    $index = [int](Invoke-Driver $script:rig 'create' @($name))[0]
                    if ($plan[$name].Count -eq 0) { continue }
                    $list = Join-Path $music "$name.txt"
                    [IO.File]::WriteAllLines($list, [string[]]@($plan[$name] | ForEach-Object { "file://$_" }), (New-Object Text.UTF8Encoding $false))
                    [void](Invoke-Driver $script:rig 'additemsfile' @("$index", 'end', $list) 120)
                }
                $state = Get-State
                $byName = @{}
                foreach ($p in $state) { $byName[$p.Name] = $p.Index }
                try { [void](Invoke-Driver $script:rig 'autoplaylist' @("$($byName['Mu'])", '%path% HAS s59')); Note "${label}: Mu is an autoplaylist" } catch { Note "${label}: autoplaylist refused: $($_.Exception.Message)" }
                Note "${label}: Nu lock: $((Invoke-Driver $script:rig 'probelock' @("$($byName['Nu'])", 'Probe lock'))[0])"
                foreach ($name in $plan.Keys) { if ($plan[$name].Count -gt 0) { Note "${label}: $name files read: $(Read-Info $byName[$name])" } }
                foreach ($name in @('Alpha', 'Beta', 'Gamma', 'Kappa', 'Lambda')) { Note "${label}: $name lengths: $((Invoke-Driver $script:rig 'titles' @("$($byName[$name])", '[%length_seconds%]')) -join ' ' -replace "`t", ' ')" }
                [void](Show-State 'at the start')

                Write-Rig '---- the window and its header'
                $script:manager = Open-Manager
                Assert-Rig ($script:manager -ne [IntPtr]::Zero) "${label}: the Playlist Manager window opened"
                if ($script:manager -eq [IntPtr]::Zero) { continue }
                Note "${label}: opened at $([ManagerProbe]::Bounds($script:manager) -join ',')"
                foreach ($line in [ManagerProbe]::Children($script:manager)) { Note "${label} child: $line" }
                $script:listClass = if ($definition.name -eq '1.6.20' -and $kind -eq 'builtin') { '{4B94B650-C2D8-40de-A0AD-E8FADF62D56C}' } else { 'libPPUI:CListControl' }
                Use-Manager
                if (-not (Test-Front 'the whole probe')) { Save-Screen "$label-not-in-front"; continue }
                $columns = Show-Header 'at first'
                Save-Screen "$label-01-window"

                $headerBounds = [ManagerProbe]::Bounds($script:header)
                $hx = $headerBounds[0] + 20
                $hy = [int](($headerBounds[1] + $headerBounds[3]) / 2)
                [void](Invoke-Mouse { [ManagerProbe]::RightClick($hx, $hy) } 'header right-click')
                $menu = Show-Menus 'header menu'
                Save-Screen "$label-02-header-menu"
                Close-Menus
                for ($pass = 0; $pass -lt 6; $pass++) {
                    [void](Invoke-Mouse { [ManagerProbe]::RightClick($hx, $hy) } 'header right-click')
                    Start-Sleep -Milliseconds 400
                    [void](Send-Keys '{DOWN}{RIGHT}' 'opening the Columns submenu')
                    $items = @([ManagerProbe]::OpenMenus())
                    if ($pass -eq 0) { foreach ($item in $items) { Note "${label} header menu, Columns open: $item" }; Save-Screen "$label-02b-columns-menu" }
                    $blocks = @()
                    $current = $null
                    foreach ($item in $items) {
                        if ($item -like 'menu *') { $current = New-Object System.Collections.Generic.List[string]; $blocks += ,$current; continue }
                        if ($null -ne $current) { $current.Add($item) }
                    }
                    $subBlocks = @($blocks | Where-Object { @($_ | Where-Object { $_ -match '\[Columns\]' }).Count -eq 0 })
                    if ($subBlocks.Count -ne 1) { Note "${label}: the Columns submenu was not found ($($blocks.Count) menus open)"; Close-Menus; break }
                    $usable = @($subBlocks[0] | Where-Object { $_ -notmatch 'separator' })
                    $choice = @($usable | Where-Object { $_ -notmatch 'checked|grayed|disabled|submenu' })
                    if ($choice.Count -eq 0) { Close-Menus; break }
                    $steps = [array]::IndexOf($usable, $choice[0])
                    [void](Send-Keys ('{DOWN}' * $steps + '{ENTER}') 'choosing a column')
                    Note "${label}: column switched on: $($choice[0])"
                    Start-Sleep -Milliseconds 400
                    Close-Menus
                }
                Update-Geometry
                $columns = Show-Header 'after turning every column on'
                Save-Screen "$label-03-all-columns"

                Write-Rig '---- finding the rows'
                $script:rowHeight = 0
                foreach ($guess in 19, 18, 20, 17, 21, 22, 16, 23, 24) {
                    $script:rowHeight = $guess
                    $ok = $true
                    foreach ($row in 3, 10) {
                        Set-Active 0
                        if (-not (Invoke-Mouse { [ManagerProbe]::RightClick((Get-RowX), (Get-RowY $row)) } "right-click row $row")) { $ok = $false; break }
                        $menuItems = @([ManagerProbe]::OpenMenus())
                        if ($menuItems.Count -eq 0) { $ok = $false; break }
                        [void](Send-Keys '{DOWN}{ENTER}' 'the first item of the row menu')
                        $active = Get-Active
                        if ($active -ne $state[$row].Name) { $ok = $false; Close-Menus; break }
                    }
                    if ($ok) { break }
                    $script:rowHeight = 0
                }
                Note "${label}: rows begin at y $($script:firstRow), $($script:rowHeight) pixels each (0 = not found)"
                if ($script:rowHeight -eq 0) { Save-Screen "$label-no-rows"; continue }

                Write-Rig '---- menus'
                Use-Manager
                [void](Invoke-Mouse { [ManagerProbe]::RightClick((Get-RowX), (Get-RowY $byName['Alpha'])) } 'right-click Alpha')
                [void](Show-Menus 'menu on Alpha')
                Save-Screen "$label-04-row-menu"
                Close-Menus
                $emptyY = $script:listBounds[3] - 30
                [void](Invoke-Mouse { [ManagerProbe]::RightClick((Get-RowX), $emptyY) } 'right-click the empty area')
                [void](Show-Menus 'menu on the empty area')
                Save-Screen "$label-05-empty-menu"
                Close-Menus
                [void](Invoke-Mouse { [ManagerProbe]::RightClick((Get-RowX), (Get-RowY $byName['Mu'])) } 'right-click the autoplaylist')
                [void](Show-Menus 'menu on the autoplaylist Mu')
                Close-Menus
                [void](Invoke-Mouse { [ManagerProbe]::RightClick((Get-RowX), (Get-RowY $byName['Nu'])) } 'right-click the locked playlist')
                [void](Show-Menus 'menu on the locked Nu')
                Close-Menus

                Write-Rig '---- clicks'
                Use-Manager
                Set-Active 0
                [void](Invoke-Mouse { [ManagerProbe]::Click((Get-RowX), (Get-RowY $byName['Beta'])) } 'click Beta')
                Note "${label}: active after one click on Beta: $(Get-Active)"
                Set-Active 0
                [void](Invoke-Mouse { [ManagerProbe]::DoubleClick((Get-RowX), (Get-RowY $byName['Gamma'])) } 'double-click Gamma')
                Start-Sleep -Milliseconds 600
                Note "${label}: after a double click on Gamma: active $(Get-Active); $((Invoke-Driver $script:rig 'playback') -join ' ' -replace "`t", '=')"
                [void](Show-State 'after the double click on Gamma')
                [void](Invoke-Driver $script:rig 'stop')
                Show-Others 'after the double click'
                Close-Menus
                Set-Active 0
                [void](Invoke-Mouse { [ManagerProbe]::MiddleClick((Get-RowX), (Get-RowY $byName['Delta'])) } 'middle-click Delta')
                [void](Show-State 'after a middle click on Delta')
                $before = (Get-State).Count
                [void](Invoke-Mouse { [ManagerProbe]::DoubleClick((Get-RowX), $emptyY) } 'double-click the empty area')
                Start-Sleep -Milliseconds 600
                [void](Show-State "after a double click on the empty area ($before playlists before)")
                Show-Edit 'after the double click on the empty area' | Out-Null
                Close-Edit
                Show-Others 'after the empty-area double click'

                Write-Rig '---- keys, read through Enter'
                Use-Manager
                Set-Active 0
                [void](Invoke-Mouse { [ManagerProbe]::Click((Get-RowX), (Get-RowY $byName['Alpha'])) } 'click Alpha')
                [void](Send-Keys '{DOWN}{ENTER}' 'Down, Enter')
                Note "${label}: Alpha, Down, Enter -> active $(Get-Active)"
                [void](Send-Keys '{END}{ENTER}' 'End, Enter')
                Note "${label}: End, Enter -> active $(Get-Active)"
                [void](Send-Keys '{HOME}{ENTER}' 'Home, Enter')
                Note "${label}: Home, Enter -> active $(Get-Active)"
                [void](Send-Keys '{PGDN}{ENTER}' 'PageDown, Enter')
                Note "${label}: PageDown, Enter -> active $(Get-Active)"
                [void](Send-Keys '{HOME}' 'Home')
                [void](Send-Keys 'ze{ENTER}' 'typing ze, Enter')
                Note "${label}: typing ze, Enter -> active $(Get-Active)"
                [void](Send-Keys '{HOME}' 'Home')
                Start-Sleep -Seconds 2
                [void](Send-Keys 'e' 'typing e')
                Start-Sleep -Milliseconds 300
                [void](Send-Keys 'e{ENTER}' 'typing e again, Enter')
                Note "${label}: e, e, Enter -> active $(Get-Active)"
                [void](Send-Keys '{HOME} ' 'Home, Space')
                Note "${label}: Home, Space -> active $(Get-Active)"
                [void](Invoke-Mouse { [ManagerProbe]::Click((Get-RowX), (Get-RowY $byName['Alpha'])) } 'click Alpha')
                [void](Send-Keys '^{DOWN}' 'Ctrl+Down')
                [void](Show-State 'after Ctrl+Down on Alpha')
                [void](Send-Keys '%{DOWN}' 'Alt+Down')
                [void](Show-State 'after Alt+Down')
                [void](Send-Keys '^{UP}' 'Ctrl+Up')
                [void](Show-State 'after Ctrl+Up')
                [void](Send-Keys '^{HOME}{ENTER}' 'Ctrl+Home, Enter')
                Note "${label}: Ctrl+Home, Enter -> active $(Get-Active)"
                [void](Send-Keys '^a' 'Ctrl+A')
                [void](Invoke-Mouse { [ManagerProbe]::RightClick((Get-RowX), (Get-RowY 2)) } 'right-click after Ctrl+A')
                [void](Show-Menus 'menu after Ctrl+A')
                Close-Menus

                Write-Rig '---- multiple selection'
                Use-Manager
                [void](Invoke-Mouse { [ManagerProbe]::Click((Get-RowX), (Get-RowY $byName['Alpha'])) } 'click Alpha')
                [void](Invoke-Mouse { [ManagerProbe]::ModifiedClick(0x10, (Get-RowX), (Get-RowY $byName['Gamma'])) } 'Shift+click Gamma')
                [void](Invoke-Mouse { [ManagerProbe]::ModifiedClick(0x11, (Get-RowX), (Get-RowY $byName['Epsilon'])) } 'Ctrl+click Epsilon')
                [void](Invoke-Mouse { [ManagerProbe]::RightClick((Get-RowX), (Get-RowY $byName['Beta'])) } 'right-click Beta in the selection')
                [void](Show-Menus 'menu with Alpha to Gamma and Epsilon selected')
                Close-Menus
                [System.Windows.Forms.Clipboard]::Clear()
                [void](Send-Keys '^c' 'Ctrl+C with four selected')
                Show-Clipboard 'after Ctrl+C with Alpha to Gamma and Epsilon selected'
                [void](Send-Keys '{ENTER}' 'Enter with four selected')
                Note "${label}: Enter with four selected -> active $(Get-Active)"

                Write-Rig '---- rename'
                Use-Manager
                Set-Active 0
                [void](Invoke-Mouse { [ManagerProbe]::Click((Get-RowX), (Get-RowY $byName['Iota'])) } 'click Iota')
                [void](Send-Keys '{F2}' 'F2')
                $editing = Show-Edit 'after F2 on Iota'
                Show-Others 'after F2'
                Save-Screen "$label-06-rename"
                if ($editing) {
                    [void](Send-Keys '^a' 'Ctrl+A in the edit box')
                    [void](Send-Keys 'Iota renamed{ENTER}' 'typing a name and Enter')
                    Note "${label}: name after typing and Enter: $((Get-State)[$byName['Iota']].Name)"
                    [void](Send-Keys '{F2}' 'F2 again')
                    [void](Send-Keys '^aNot kept{ESC}' 'typing and Esc')
                    Note "${label}: name after typing and Esc: $((Get-State)[$byName['Iota']].Name)"
                    [void](Send-Keys '{F2}' 'F2 for an empty name')
                    [void](Send-Keys '^a{DEL}{ENTER}' 'an empty name and Enter')
                    Note "${label}: name after an empty name and Enter: [$((Get-State)[$byName['Iota']].Name)]"
                    Show-Others 'after an empty name'
                    Close-Edit
                    [void](Send-Keys '{F2}' 'F2 then clicking elsewhere')
                    [void](Send-Keys '^aClicked away' 'typing before clicking away')
                    [void](Invoke-Mouse { [ManagerProbe]::Click((Get-RowX), (Get-RowY $byName['Alpha'])) } 'click Alpha while editing')
                    Note "${label}: name after typing and clicking another row: $((Get-State)[$byName['Iota']].Name)"
                } else {
                    Show-Others 'after F2 without an edit box'
                    Close-Edit
                }
                [void](Invoke-Mouse { [ManagerProbe]::Click((Get-RowX), (Get-RowY $byName['Nu'])) } 'click the locked Nu')
                [void](Send-Keys '{F2}' 'F2 on the locked Nu')
                [void](Show-Edit 'after F2 on the locked Nu')
                Show-Others 'after F2 on the locked Nu'
                Close-Edit
                [void](Invoke-Mouse { [ManagerProbe]::Click((Get-RowX), (Get-RowY $byName['Beta'])) } 'click Beta once')
                Start-Sleep -Milliseconds 900
                [void](Invoke-Mouse { [ManagerProbe]::Click((Get-RowX), (Get-RowY $byName['Beta'])) } 'click Beta again')
                Start-Sleep -Milliseconds 1200
                [void](Show-Edit 'after a slow second click on Beta')
                Close-Edit

                Write-Rig '---- new, cut, copy, paste, remove'
                Use-Manager
                $before = Get-State
                [void](Invoke-Mouse { [ManagerProbe]::Click((Get-RowX), (Get-RowY $byName['Gamma'])) } 'click Gamma')
                [void](Send-Keys '^n' 'Ctrl+N')
                [void](Show-Edit 'after Ctrl+N with Gamma selected')
                Save-Screen "$label-07-new"
                Close-Edit
                [void](Show-State 'after Ctrl+N with Gamma selected, and Esc')
                $leaderIdGuid = '647A018B-05AA-4232-A7B3-6BD03BBD55EB'
                $holders = {
                    param([string]$name)
                    $found = @((Get-State) | Where-Object { $_.Name -ceq $name })
                    $with = @($found | Where-Object { (Invoke-Driver $script:rig 'getprop' @("$($_.Index)", $leaderIdGuid))[0] -like 'present*' })
                    return "$($with.Count) of $($found.Count)"
                }
                [void](Invoke-Driver $script:rig 'setprop' @("$($byName['Beta'])", $leaderIdGuid, '00112233445566778899aabbccddeeff'))
                [void](Invoke-Mouse { [ManagerProbe]::Click((Get-RowX), (Get-RowY $byName['Beta'])) } 'click Beta')
                [System.Windows.Forms.Clipboard]::Clear()
                [void](Send-Keys '^c' 'Ctrl+C on Beta')
                Show-Clipboard 'after Ctrl+C on Beta'
                [void](Invoke-Mouse { [ManagerProbe]::Click((Get-RowX), (Get-RowY $byName['Alpha'])) } 'click Alpha')
                [void](Send-Keys '^v' 'Ctrl+V with Alpha selected')
                [void](Show-State 'after Ctrl+V with Alpha selected')
                $betaHolders = & $holders 'Beta'
                Write-Rig "${label}: playlists named Beta holding the leader id after the paste: $betaHolders"
                if ($kind -eq 'unison') { Assert-Rig ($betaHolders -eq '1 of 2') "${label}: a pasted copy of a playlist that is still there does not take its leader id ($betaHolders)" }
                $state = Get-State
                $last = $state.Count - 1
                $cutName = @($state | Where-Object { $_.Index -eq $byName['Delta'] })[0].Name
                [void](Invoke-Driver $script:rig 'setprop' @("$($byName['Delta'])", $leaderIdGuid, 'ffeeddccbbaa99887766554433221100'))
                [void](Invoke-Mouse { [ManagerProbe]::Click((Get-RowX), (Get-RowY $byName['Delta'])) } 'click Delta')
                [void](Send-Keys '^x' 'Ctrl+X on Delta')
                [void](Show-State 'after Ctrl+X on Delta')
                Show-Clipboard 'after Ctrl+X on Delta'
                [void](Invoke-Mouse { [ManagerProbe]::Click((Get-RowX), $emptyY) } 'click the empty area')
                [void](Send-Keys '^v' 'Ctrl+V with nothing selected')
                [void](Show-State 'after Ctrl+V with nothing selected')
                $cutHolders = & $holders $cutName
                Write-Rig "${label}: playlists named $cutName holding the leader id after cut and paste: $cutHolders"
                if ($kind -eq 'unison') { Assert-Rig ($cutHolders -eq '1 of 1') "${label}: a playlist cut and pasted keeps its leader id ($cutName, $cutHolders)" }
                [System.Windows.Forms.Clipboard]::SetText('plain text, not a playlist')
                [void](Send-Keys '^v' 'Ctrl+V with text on the clipboard')
                [void](Show-State 'after Ctrl+V with text on the clipboard')
                $files = New-Object System.Collections.Specialized.StringCollection
                [void]$files.Add($wav['s59'])
                [void]$files.Add($wav['s3600'])
                [System.Windows.Forms.Clipboard]::SetFileDropList($files)
                [void](Send-Keys '^v' 'Ctrl+V with files on the clipboard')
                [void](Show-State 'after Ctrl+V with two files on the clipboard')
                $state = Get-State
                $zeta = @($state | Where-Object { $_.Name -ceq 'Zeta' })[0].Index
                [void](Invoke-Mouse { [ManagerProbe]::Click((Get-RowX), (Get-RowY $zeta)) } 'click Zeta')
                [void](Send-Keys '{DEL}' 'Del on Zeta')
                Show-Others 'after Del'
                [void](Show-State 'after Del on Zeta')
                Note "${label}: recycler after Del: $((Invoke-Driver $script:rig 'recycler') -join ' | ' -replace "`t", ' ')"
                [void](Send-Keys '^z' 'Ctrl+Z')
                [void](Show-State 'after Ctrl+Z')

                Write-Rig '---- dragging'
                Use-Manager
                $state = Get-State
                $alpha = @($state | Where-Object { $_.Name -ceq 'Alpha' })[0].Index
                $eta = @($state | Where-Object { $_.Name -ceq 'Eta' })[0].Index
                [void](Invoke-Mouse { [ManagerProbe]::Drag((Get-RowX), (Get-RowY $alpha), (Get-RowX), (Get-RowY $eta), 14) } 'drag Alpha onto Eta')
                [void](Show-State 'after dragging Alpha onto Eta')
                Show-Others 'after the drag'
                $state = Get-State
                $alpha = @($state | Where-Object { $_.Name -ceq 'Alpha' })[0].Index
                [void](Invoke-Mouse { [ManagerProbe]::Drag((Get-RowX), (Get-RowY $alpha), (Get-RowX), $emptyY, 14) } 'drag Alpha to the empty area')
                [void](Show-State 'after dragging Alpha to the empty area')
                $state = Get-State
                $beta = @($state | Where-Object { $_.Name -ceq 'Beta' })[0].Index
                [void](Invoke-Mouse { [ManagerProbe]::Drag((Get-RowX), (Get-RowY $beta), (Get-RowX), (Get-RowY 0) - 4, 14) } 'drag Beta above the first row')
                [void](Show-State 'after dragging Beta above the first row')
                Save-Screen "$label-08-after-drags"

                Write-Rig '---- dropping files'
                Use-Manager
                $state = Get-State
                $dropRow = @($state | Where-Object { $_.Name -ceq 'Theta' })[0]
                $from = Get-DropStart
                [ManagerProbe]::Shot = Join-Path $Out "$label-08c-dropping-on-a-row.png"
                Note "${label}: dropping two files on Theta: $([ManagerProbe]::DragFiles([string[]]@($wav['s59'], $wav['s1']), $from[0], $from[1], (Get-RowX), (Get-RowY $dropRow.Index)))"
                Start-Sleep -Milliseconds 800
                Show-Others 'after dropping files on a row'
                [void](Show-State 'after dropping two files on Theta')
                Use-Manager
                $from = Get-DropStart
                [ManagerProbe]::Shot = Join-Path $Out "$label-08d-dropping-on-the-empty-area.png"
                Note "${label}: dropping two files on the empty area: $([ManagerProbe]::DragFiles([string[]]@($wav['s59'], $wav['s1']), $from[0], $from[1], (Get-RowX), (Get-EmptyY)))"
                Start-Sleep -Milliseconds 800
                Show-Others 'after dropping files on the empty area'
                [void](Show-State 'after dropping two files on the empty area')
                Use-Manager
                $from = Get-DropStart
                [ManagerProbe]::Shot = ''
                Note "${label}: dropping the music folder on the empty area: $([ManagerProbe]::DragFiles([string[]]@($music), $from[0], $from[1], (Get-RowX), (Get-EmptyY)))"
                Start-Sleep -Seconds 2
                Show-Others 'after dropping a folder'
                [void](Show-State 'after dropping the music folder on the empty area')
                Save-Screen "$label-08b-after-drops"

                Write-Rig '---- dragging a track from the playlist view onto a playlist'
                Use-Manager
                $state = Get-State
                $sourceRow = @($state | Where-Object { $_.Name -ceq 'Delta' })[0]
                $intoRow = @($state | Where-Object { $_.Name -ceq 'Kappa' })[0]
                Set-Active $sourceRow.Index
                $mainTitle = "foobar2000 v$($definition.name -replace '-x(64|86)$', '')"
                $main = [ManagerProbe]::FindTop([uint32]$script:rig.Process.Id, $mainTitle)
                if ($main -eq [IntPtr]::Zero) {
                    Note "${label}: no main window titled '$mainTitle'"
                } else {
                    [ManagerProbe]::Move($main, 640, 80, 380, 560)
                    Start-Sleep -Milliseconds 500
                    $viewHeader = [ManagerProbe]::Bounds([ManagerProbe]::FindChild($main, 'SysHeader32'))
                    [void][ManagerProbe]::Front($script:manager)
                    [ManagerProbe]::Shot = Join-Path $Out "$label-08e-dragging-a-track.png"
                    $dragged = [ManagerProbe]::DragAcross($viewHeader[0] + 60, $viewHeader[3] + 10, (Get-RowX), (Get-RowY $intoRow.Index), 20)
                    [ManagerProbe]::Shot = ''
                    Start-Sleep -Milliseconds 800
                    Note "${label}: dragged the first track of Delta from the playlist view onto Kappa: $dragged"
                    [void](Show-State 'after dragging a track from the playlist view onto Kappa')
                }

                Write-Rig '---- live changes, the playing playlist, a long name'
                Use-Manager
                $state = Get-State
                [void](Invoke-Driver $script:rig 'rename' @("$($state.Count - 1)", 'A long playlist name that does not fit in the name column of this window at all, not even close'))
                Add-Files 1 @($wav['s59'])
                [void](Invoke-Driver $script:rig 'setplaying' @('2'))
                Set-Active 3
                Start-Sleep -Milliseconds 800
                [void](Show-State 'after renaming the last, adding to the second, playing the third, activating the fourth')
                Save-Screen "$label-09-live"
                $hoverY = Get-RowY ((Get-State).Count - 1)
                [ManagerProbe]::Front($script:manager) | Out-Null
                if ([ManagerProbe]::PointIsTarget((Get-RowX), $hoverY)) { [ManagerProbe]::Hover((Get-RowX), $hoverY) } else { Note "${label}: the long name is not under the cursor point" }
                Start-Sleep -Seconds 2
                Show-Others 'while hovering the long name'
                Save-Screen "$label-10-hover"
                Note "${label}: play: $((Invoke-Driver $script:rig 'play' @('0', '0')) -join ' ' -replace "`t", '=')"
                Start-Sleep -Seconds 2
                Note "${label}: playback: $((Invoke-Driver $script:rig 'playback') -join ' ' -replace "`t", '=')"
                Save-Screen "$label-11-playing"
                Show-Others 'after play'
                [void](Invoke-Driver $script:rig 'stop')
                Close-Menus

                Write-Rig '---- the window itself'
                [void](Invoke-Driver $script:rig 'mainmenuname' @($script:menuName))
                Start-Sleep -Milliseconds 800
                Note "${label}: after choosing View > Playlist Manager again while it is open: open = $([ManagerProbe]::FindTop([uint32]$script:rig.Process.Id, $script:windowTitle) -ne [IntPtr]::Zero)"
                $script:manager = Open-Manager
                [ManagerProbe]::Window = $script:manager
                [ManagerProbe]::Move($script:manager, 200, 150, 430, 480)
                Start-Sleep -Milliseconds 300
                [void](Send-Keys '{ESC}' 'Esc on the window')
                Note "${label}: after Esc: open = $([ManagerProbe]::FindTop([uint32]$script:rig.Process.Id, $script:windowTitle) -ne [IntPtr]::Zero)"
                $script:manager = Open-Manager
                [ManagerProbe]::Window = $script:manager
                Note "${label}: reopened at $([ManagerProbe]::Bounds($script:manager) -join ',') (set to 200,150 430x480 before closing)"
                Update-Geometry
                $columns = Show-Header 'after reopening'
                $stopped = Stop-Rig $script:rig
                Assert-Rig $stopped.Clean "$label closed cleanly with the window open"
                Assert-Rig ((Start-Rig $script:rig) -ge 0) "$label started again"
                [ManagerProbe]::Target = [uint32]$script:rig.Process.Id
                Start-Sleep -Seconds 2
                $again = [ManagerProbe]::FindTop([uint32]$script:rig.Process.Id, $script:windowTitle)
                Note "${label}: after a restart the window is open by itself: $($again -ne [IntPtr]::Zero)"
                $script:manager = Open-Manager
                [ManagerProbe]::Window = $script:manager
                Note "${label}: after a restart it opens at $([ManagerProbe]::Bounds($script:manager) -join ',')"
                Update-Geometry
                $columns = Show-Header 'after the restart'
                Save-Screen "$label-12-after-restart"
                $stopped = Stop-Rig $script:rig
                Assert-Rig $stopped.Clean "$label closed cleanly"
            } catch {
                Assert-Rig $false "${label} stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
                Save-Screen "$label-stopped"
            } finally {
                Close-Menus
                Stop-RigHard $script:rig
            }
        }
    }
    if ($Target -eq 'both') {
        $logLines = @(Get-Content (Join-Path $Out 'rig.log') -Encoding UTF8)
        foreach ($definition in $definitions) {
            $sides = @{}
            foreach ($kind in 'builtin', 'unison') {
                $prefix = "note: $($definition.name)-$kind"
                $sides[$kind] = @($logLines | ForEach-Object {
                    $at = $_.IndexOf($prefix)
                    if ($at -lt 0) { return }
                    $text = $_.Substring($at + $prefix.Length)
                    $text = $text -replace 'Unison Playlist Manager', 'Playlist Manager'
                    if ($text -match '\bSync\b' -or $text -like ' child: *') { return }
                    $text = $text -replace 'rect=\S+', 'rect=*' -replace '\b0x[0-9A-Fa-f]+\b', '#' -replace '\b[0-9A-F]{5,}\b', '#' -replace '\d+(\.\d+)? ms\b', '* ms' -replace 'at -?\d+,-?\d+,-?\d+,-?\d+', 'at *'
                    $text
                })
            }
            $difference = @(Compare-Object $sides['builtin'] $sides['unison'] -SyncWindow 0 -CaseSensitive)
            $file = Join-Path $Out "$($definition.name)-differences.txt"
            [IO.File]::WriteAllLines($file, [string[]]@($difference | ForEach-Object { "$($_.SideIndicator) $($_.InputObject)" }), (New-Object Text.UTF8Encoding $false))
            Assert-Rig ($sides['builtin'].Count -gt 20 -and $difference.Count -eq 0) "$($definition.name): the Unison Playlist Manager did what the built-in one did in every recorded step ($($sides['builtin'].Count) and $($sides['unison'].Count) notes, $($difference.Count) lines differ; $file)"
        }
    }
} catch {
    Assert-Rig $false "manager stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
} finally {
    Remove-Item $music -Recurse -Force -ErrorAction SilentlyContinue
    Complete-RigRun $Out
}

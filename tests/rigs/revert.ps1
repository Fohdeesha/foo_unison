#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

Add-Type -AssemblyName System.Windows.Forms, System.Drawing

$idRole = 1101
$idPort = 1103
$idStatus = 1106
$idMain = 1109
$idAddress = 1112
$panelTitle = 'Unison Playlist Manager'
$revert = 'Revert to leader'
$mirrorProperty = '9B526E5C-C5B7-4FE6-B2E7-C4DDFC882998'
$cache = Join-Path $root 'cache'
$bin = Join-Path $root 'build\bin'
$port = 48263

$probeCode = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public static class RevertProbe {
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
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr window, uint flags);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern void mouse_event(uint flags, uint x, uint y, uint data, UIntPtr extra);
    [DllImport("user32.dll")] static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr window, uint message, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern int GetMenuItemCount(IntPtr menu);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetMenuString(IntPtr menu, uint item, StringBuilder text, int capacity, uint flags);
    [DllImport("user32.dll")] static extern uint GetMenuState(IntPtr menu, uint item, uint flags);
    [DllImport("user32.dll")] static extern bool MoveWindow(IntPtr window, int x, int y, int width, int height, bool repaint);
    [DllImport("oleacc.dll")] static extern int AccessibleObjectFromWindow(IntPtr window, uint id, ref Guid iid, [MarshalAs(UnmanagedType.IUnknown)] out object result);

    static string ClassOf(IntPtr window) { var text = new StringBuilder(256); GetClassName(window, text, text.Capacity); return text.ToString(); }
    static string TextOf(IntPtr window) { var text = new StringBuilder(512); GetWindowText(window, text, text.Capacity); return text.ToString(); }
    static uint OwnerOf(IntPtr window) { uint owner; GetWindowThreadProcessId(window, out owner); return owner; }

    public static IntPtr Child(IntPtr parent, string className) {
        IntPtr result = IntPtr.Zero;
        EnumChildWindows(parent, (child, p) => {
            if (IsWindowVisible(child) && string.Equals(ClassOf(child), className, StringComparison.Ordinal)) { result = child; return false; }
            return true;
        }, IntPtr.Zero);
        return result;
    }

    public static int[] Bounds(IntPtr window) {
        Rect rect;
        if (!GetWindowRect(window, out rect)) return new int[0];
        return new int[] { rect.Left, rect.Top, rect.Right, rect.Bottom };
    }

    public static void Move(IntPtr window, int x, int y, int width, int height) { MoveWindow(window, x, y, width, height, true); }

    public static string Foreground() { IntPtr w = GetForegroundWindow(); return string.Format("{0} [{1}] pid {2}", ClassOf(w), TextOf(w), OwnerOf(w)); }

    public static bool Front(IntPtr window) {
        if (GetForegroundWindow() == window) return true;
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

    static bool Over(IntPtr window, int x, int y) {
        IntPtr found = WindowFromPoint(new Point { X = x, Y = y });
        return found != IntPtr.Zero && GetAncestor(found, 2) == window;
    }

    static void Press(uint down, uint up) { mouse_event(down, 0, 0, 0, UIntPtr.Zero); mouse_event(up, 0, 0, 0, UIntPtr.Zero); }

    public static bool Click(IntPtr window, int x, int y) {
        if (!Over(window, x, y) || GetForegroundWindow() != window) return false;
        SetCursorPos(x, y); Thread.Sleep(60); Press(0x0002, 0x0004);
        return true;
    }

    public static bool CtrlClick(IntPtr window, int x, int y) {
        if (!Over(window, x, y) || GetForegroundWindow() != window) return false;
        keybd_event(0x11, 0, 0, UIntPtr.Zero); Thread.Sleep(60);
        SetCursorPos(x, y); Thread.Sleep(60); Press(0x0002, 0x0004); Thread.Sleep(60);
        keybd_event(0x11, 0, 2, UIntPtr.Zero);
        return true;
    }

    public static bool RightClick(IntPtr window, int x, int y) {
        if (!Over(window, x, y) || GetForegroundWindow() != window) return false;
        SetCursorPos(x, y); Thread.Sleep(60); Press(0x0008, 0x0010);
        return true;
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
            int left = 0, top = 0, width = 0, height = 0;
            try { name = accessible.get_accName(i) ?? ""; } catch { }
            try { description = accessible.get_accDescription(i) ?? ""; } catch { }
            try { accessible.accLocation(out left, out top, out width, out height, i); } catch { }
            rows.Add(name + "\t" + description + "\t" + left + "," + top + "," + width + "," + height);
        }
        return rows;
    }

    public static List<string> OpenMenus() {
        var lines = new List<string>();
        int level = 0;
        EnumWindows((window, p) => {
            if (!IsWindowVisible(window) || ClassOf(window) != "#32768") return true;
            IntPtr menu = SendMessage(window, 0x01E1, IntPtr.Zero, IntPtr.Zero);
            if (menu == IntPtr.Zero) { lines.Add("menu window without a menu handle"); return true; }
            level++;
            lines.Add("menu " + level);
            int count = GetMenuItemCount(menu);
            for (int i = 0; i < count; i++) {
                var text = new StringBuilder(256);
                GetMenuString(menu, (uint)i, text, text.Capacity, 0x400);
                uint state = GetMenuState(menu, (uint)i, 0x400);
                var flags = new List<string>();
                if ((state & 0x800) != 0) flags.Add("separator");
                if ((state & 0x1) != 0) flags.Add("grayed");
                if ((state & 0x2) != 0) flags.Add("disabled");
                if ((state & 0x10) != 0) flags.Add("submenu");
                if ((state & 0x80) != 0) flags.Add("hilite");
                lines.Add(string.Format("{0}: [{1}] {2}", i, text.ToString().Replace("\t", " <tab> "), string.Join(",", flags)));
            }
            return true;
        }, IntPtr.Zero);
        return lines;
    }
}
'@
if (-not ('RevertProbe' -as [type])) { Add-Type -TypeDefinition $probeCode -ReferencedAssemblies 'Accessibility' }

function Note($text) { Write-Rig "note: $text" }

function Save-Screen([string]$name) {
    Start-Sleep -Milliseconds 500
    Save-RigScreenshot (Join-Path $Out "$name.png")
}

function New-Instance([string]$name, [string]$installer, [string]$platform) {
    $rig = New-Rig -Root (Join-Path $root 'rigs') -Name $name -Installer (Join-Path $cache $installer) -Platform $platform
    Add-RigComponent $rig (Join-Path $bin "$platform\foo_unison_testdriver.dll")
    Add-RigComponent $rig (Join-Path $bin "$platform\foo_unison.dll")
    Assert-Rig ((Start-Rig $rig) -ge 0) "$name started"
    Assert-Rig (Close-RigFirstRunDialog $rig) "${name}: closed the first-run appearance dialog"
    return $rig
}

function Tracks([string]$folder, [int[]]$numbers) {
    return @($numbers | ForEach-Object { "file://D:\Music\$folder\{0:D2}.flac" -f $_ })
}

function Mine([string]$name) {
    return "file://D:\Music\Mine\$name.flac"
}

function Add-Playlist($rig, [string]$name, [string[]]$paths) {
    $index = (Invoke-Driver $rig 'create' @($name))[0]
    if ($paths.Count -gt 0) { [void](Invoke-Driver $rig 'additems' (@($index, 'end') + ($paths | ForEach-Object { "0`t$_" }))) }
    return $index
}

function Get-Snapshot($rig) {
    $lists = New-Object System.Collections.Generic.List[object]
    $current = $null
    $lines = Invoke-Driver $rig 'dump' @($mirrorProperty) 60
    foreach ($line in $lines) {
        if ($line.StartsWith("P`t")) {
            $parts = $line -split "`t"
            $current = [pscustomobject]@{ Index = [int]$parts[1]; Name = $parts[2]; Mirror = $false; Paths = New-Object System.Collections.Generic.List[string] }
            $lists.Add($current)
        } elseif ($line.StartsWith("X`t") -and $current) {
            $current.Mirror = $true
        } elseif ($line.StartsWith("E`t") -and $current) {
            $current.Paths.Add((($line -split "`t", 3)[2] -replace '\\\\', '\'))
        }
    }
    return ,$lists.ToArray()
}

function Get-List($rig, [string]$name) {
    $found = @((Get-Snapshot $rig) | Where-Object { $_.Name -ceq $name })
    if ($found.Count -eq 0) { return $null }
    return $found[0]
}

function Short($paths) {
    return (@($paths | ForEach-Object { ($_ -split '\\')[-2] + ' ' + [IO.Path]::GetFileNameWithoutExtension($_) }) -join ', ')
}

function Assert-List($rig, [string]$name, [string[]]$expected, [string]$what, [double]$timeout = 20) {
    $same = Wait-RigUntil { $list = Get-List $rig $name; $list -and $list.Mirror -and (($list.Paths -join '|') -ceq ($expected -join '|')) } $timeout
    $list = Get-List $rig $name
    $seen = if ($list) { "$(Short $list.Paths)$(if (-not $list.Mirror) { ' (not a mirror)' })" } else { 'missing' }
    Assert-Rig $same "$($rig.Name): $what ($seen)"
}

function Assert-Stays($rig, [string]$name, [string[]]$expected, [string]$what, [double]$seconds = 4) {
    Start-Sleep -Seconds $seconds
    $list = Get-List $rig $name
    $same = $list -and $list.Mirror -and (($list.Paths -join '|') -ceq ($expected -join '|'))
    $seen = if ($list) { "$(Short $list.Paths)$(if (-not $list.Mirror) { ' (not a mirror)' })" } else { 'missing' }
    Assert-Rig $same "$($rig.Name): $what ($seen)"
}

function Find-Index($rig, [string]$name) {
    $list = Get-List $rig $name
    if (-not $list) { throw "no playlist $name on $($rig.Name)" }
    return $list.Index
}

function Get-BackupFolders($rig) {
    $folders = New-Object System.Collections.Generic.List[object]
    $current = $null
    $file = $null
    $lines = Invoke-Driver $rig 'backups' @() 120
    foreach ($line in $lines) {
        $parts = $line -split "`t"
        if ($parts[0] -eq 'B') {
            $current = [pscustomobject]@{ Name = $parts[1]; Files = New-Object System.Collections.Generic.List[object] }
            $folders.Add($current)
            $file = $null
        } elseif ($parts[0] -eq 'F' -and $current) {
            $file = [pscustomobject]@{ Name = $parts[1]; Problem = $parts[3]; Paths = New-Object System.Collections.Generic.List[string] }
            $current.Files.Add($file)
        } elseif ($parts[0] -eq 'E' -and $file) {
            $file.Paths.Add((($line -split "`t", 3)[2] -replace '\\\\', '\'))
        }
    }
    return ,$folders.ToArray()
}

function Get-RevertBackups($rig) {
    return ,@((Get-BackupFolders $rig) | Where-Object { $_.Name -like '* before making exact copies*' })
}

function Assert-Backup($rig, [int]$count, [hashtable]$expected, [string]$what) {
    [void](Wait-RigUntil { (Get-RevertBackups $rig).Count -ge $count } 15)
    $saved = Get-RevertBackups $rig
    Assert-Rig ($saved.Count -eq $count) "$($rig.Name): $count backup(s) before making exact copies ($(@($saved | ForEach-Object { $_.Name }) -join ', '))"
    if ($saved.Count -lt $count) { return }
    $folder = $saved[$count - 1]
    $files = $folder.Files.ToArray()
    $unread = @($files | Where-Object { $_.Problem -ne '-' } | ForEach-Object { "$($_.Name): $($_.Problem)" })
    Assert-Rig ($unread.Count -eq 0) "$($rig.Name): every file of '$($folder.Name)' reads back ($($unread -join '; '))"
    $wanted = @($expected.Keys | ForEach-Object { [pscustomobject]@{ Name = $_; Paths = [string[]]$expected[$_] } })
    $held = Compare-RigLists $wanted $files
    Assert-Rig ($held -eq '') "$($rig.Name): $what ($(@($files | ForEach-Object { "$($_.Name): $(Short $_.Paths)" }) -join '; '))$(if ($held) { ' - ' + $held })"
}

function Get-ConsoleLines($rig) {
    return ,@((Invoke-Driver $rig 'console') | Where-Object { $_.StartsWith("L`t") } | ForEach-Object { ($_ -split "`t", 2)[1] })
}

function Set-Follower($rig) {
    Assert-Rig (Open-UnisonPage $rig) "$($rig.Name): the page opens"
    $done = Set-PageChoice $rig $idRole 2
    Start-Sleep -Seconds 3
    $done = (Set-PageChoice $rig $idMain 0) -and (Set-PageText $rig $idAddress "127.0.0.1:$port") -and $done
    Assert-Rig ($done -and (Push-RigApply $rig)) "$($rig.Name): Follower applied"
    Assert-Rig (Wait-RigUntil { (Get-PageText $rig $idStatus) -like 'Connected to *' } 30) "$($rig.Name) follows: '$(Get-PageText $rig $idStatus)'"
    Assert-Rig ((Get-PageText $rig $idStatus) -like "Connected to `"$env:COMPUTERNAME`"*") "$($rig.Name) follows this PC's own test leader"
    Assert-Rig (Close-UnisonPage $rig) "$($rig.Name): the page closes"
}

function Open-Panel($rig) {
    $id = [uint32]$rig.Process.Id
    $script:panelWindow = [RigWindows]::FindWindow($id, $panelTitle)
    if ($script:panelWindow -eq [IntPtr]::Zero) {
        [void](Invoke-Driver $rig 'mainmenuname' @($panelTitle))
        [void](Wait-RigUntil { $script:panelWindow = [RigWindows]::FindWindow($id, $panelTitle); $script:panelWindow -ne [IntPtr]::Zero } 10)
    }
    if ($script:panelWindow -ne [IntPtr]::Zero) {
        [RevertProbe]::Move($script:panelWindow, 120, 60, 520, 560)
        Start-Sleep -Milliseconds 400
        [void][RevertProbe]::Front($script:panelWindow)
    }
    return $script:panelWindow
}

function Close-Panel($rig) {
    Close-Menus
    [void][RigWindows]::CloseWindow([uint32]$rig.Process.Id, $panelTitle)
    Start-Sleep -Milliseconds 400
}

function Get-Rows($window) {
    $list = [RevertProbe]::Child($window, 'libPPUI:CListControl')
    if ($list -eq [IntPtr]::Zero) { return , @() }
    return , @([RevertProbe]::Rows($list) | ForEach-Object { $p = $_ -split "`t"; [pscustomobject]@{ Name = $p[0]; Description = $p[1]; Location = $p[2] } })
}

function Get-Sync($row) {
    foreach ($part in ($row.Description -split '; ')) {
        if ($part.StartsWith('Sync: ')) { return $part.Substring(6) }
    }
    return ''
}

function Test-Column([string]$label, [string]$when, $window, [hashtable]$expected) {
    $ok = Wait-RigUntil {
        $rows = Get-Rows $window
        foreach ($key in $expected.Keys) {
            $row = @($rows | Where-Object { $_.Name -ceq $key })
            if ($row.Count -eq 0 -or (Get-Sync $row[0]) -cne $expected[$key]) { return $false }
        }
        return $true
    } 15
    $rows = Get-Rows $window
    foreach ($key in $expected.Keys) {
        $row = @($rows | Where-Object { $_.Name -ceq $key })
        $seen = if ($row.Count -gt 0) { Get-Sync $row[0] } else { '(no row)' }
        Assert-Rig ($seen -ceq $expected[$key]) "$label ${when}: the Sync column of '$key' says '$($expected[$key])' (seen '$seen')"
    }
    return $ok
}

function Get-RowPoint($window, [string]$name) {
    $row = @((Get-Rows $window) | Where-Object { $_.Name -ceq $name })
    if ($row.Count -eq 0) { return $null }
    $where = $row[0].Location -split ','
    $header = [RevertProbe]::Bounds([RevertProbe]::Child($window, 'SysHeader32'))
    if ($header.Count -lt 4) { return $null }
    return @(([int]$header[0] + 40), ([int]$where[1] + [int]([int]$where[3] / 2)))
}

function Close-Menus {
    for ($i = 0; $i -lt 4; $i++) {
        if ([RevertProbe]::OpenMenus().Count -eq 0) { return }
        [System.Windows.Forms.SendKeys]::SendWait('{ESC}')
        Start-Sleep -Milliseconds 250
    }
}

function Open-Menu($rig, $window, [string]$what, [int]$x, [int]$y) {
    Close-Menus
    if (-not [RevertProbe]::Front($window)) { Note "$($rig.Name): the panel is not in front before the menu on ${what}: $([RevertProbe]::Foreground())" }
    if (-not [RevertProbe]::RightClick($window, $x, $y)) {
        Note "$($rig.Name): right-click on $what at $x,$y not sent: $([RevertProbe]::Foreground())"
        return ,@()
    }
    [void](Wait-RigUntil { [RevertProbe]::OpenMenus().Count -gt 0 } 5)
    Start-Sleep -Milliseconds 300
    $items = @([RevertProbe]::OpenMenus())
    foreach ($item in $items) { Note "$($rig.Name) menu on ${what}: $item" }
    return ,$items
}

function Open-RowMenu($rig, $window, [string]$name) {
    $point = Get-RowPoint $window $name
    if (-not $point) { Note "$($rig.Name): no row '$name' in the panel"; return ,@() }
    return (Open-Menu $rig $window "'$name'" $point[0] $point[1])
}

function Get-ItemFlags($items, [string]$text) {
    $line = @($items | Where-Object { $_ -match "^\d+: \[$([regex]::Escape($text))\]" })
    if ($line.Count -eq 0) { return $null }
    return ($line[0] -replace '^\d+: \[[^\]]*\] ?', '')
}

function Get-ItemPlace($items, [string]$text) {
    $line = @($items | Where-Object { $_ -match "^\d+: \[$([regex]::Escape($text))\]" })
    if ($line.Count -eq 0) { return -1 }
    return [int]($line[0] -replace ':.*$', '')
}

function Test-Offered($items, [bool]$enabled) {
    $flags = Get-ItemFlags $items $revert
    if ($null -eq $flags) { return $false }
    if ($enabled) { return ($flags -notmatch 'grayed|disabled') }
    return ($flags -match 'grayed')
}

function Invoke-MenuItem([string]$text) {
    for ($i = 0; $i -lt 20; $i++) {
        $items = @([RevertProbe]::OpenMenus())
        if ($items.Count -eq 0) { return $false }
        $lit = @($items | Where-Object { $_ -match 'hilite' })
        if ($lit.Count -gt 0 -and $lit[0] -match "^\d+: \[$([regex]::Escape($text))\]") {
            [System.Windows.Forms.SendKeys]::SendWait('{ENTER}')
            Start-Sleep -Milliseconds 500
            return ([RevertProbe]::OpenMenus().Count -eq 0)
        }
        [System.Windows.Forms.SendKeys]::SendWait('{DOWN}')
        Start-Sleep -Milliseconds 150
    }
    Close-Menus
    return $false
}

function Select-Rows($rig, $window, [string[]]$names) {
    [void][RevertProbe]::Front($window)
    $first = $true
    foreach ($name in $names) {
        $point = Get-RowPoint $window $name
        if (-not $point) { Note "$($rig.Name): no row '$name' to select"; return $false }
        $done = if ($first) { [RevertProbe]::Click($window, $point[0], $point[1]) } else { [RevertProbe]::CtrlClick($window, $point[0], $point[1]) }
        if (-not $done) { Note "$($rig.Name): the click on '$name' was not sent: $([RevertProbe]::Foreground())"; return $false }
        $first = $false
        Start-Sleep -Milliseconds 700
    }
    return $true
}

$all = @()
try {
    $leader = New-Instance 'revert-leader-1.6.20' 'foobar2000_v1.6.20.exe' 'Win32'
    $one = New-Instance 'revert-follower-1.6.20' 'foobar2000_v1.6.20.exe' 'Win32'
    $two = New-Instance 'revert-follower-2.26.3-x86' 'foobar2000_v2.26.3.exe' 'Win32'
    $three = New-Instance 'revert-follower-2.26.3-x64' 'foobar2000-x64_v2.26.3.exe' 'x64'
    $all = @($leader, $one, $two, $three)
    $followers = @($one, $two, $three)

    [void](Add-Playlist $leader 'Rock' (Tracks 'Rock' (1..4)))
    [void](Add-Playlist $leader 'Jazz' (Tracks 'Jazz' (1..3)))
    [void](Add-Playlist $leader 'Blues' (Tracks 'Blues' (1..3)))
    [void](Add-Playlist $leader 'Pop' (Tracks 'Pop' (1..2)))
    [void](Add-Playlist $leader 'Soul' (Tracks 'Soul' (1..3)))
    [void](Add-Playlist $leader 'Folk' (Tracks 'Folk' (1..2)))
    foreach ($follower in $followers) { [void](Add-Playlist $follower 'Mine' @(Mine 'm1')) }

    Write-Rig '---- the leader while Off and as Leader: no Revert to leader in its menu'
    $panel = Open-Panel $leader
    Assert-Rig ($panel -ne [IntPtr]::Zero) "$($leader.Name): the Unison Playlist Manager opens"
    $items = Open-RowMenu $leader $panel 'Rock'
    Assert-Rig ($items.Count -gt 0 -and $null -eq (Get-ItemFlags $items $revert)) "$($leader.Name) while Off: the menu on Rock opened and has no '$revert'"
    Close-Panel $leader
    Assert-Rig (Open-UnisonPage $leader) "$($leader.Name): the page opens"
    Assert-Rig ((Set-PageChoice $leader $idRole 1) -and (Set-PageText $leader $idPort "$port") -and (Push-RigApply $leader)) "$($leader.Name): Leader applied"
    Assert-Rig (Wait-RigUntil { (Get-PageText $leader $idStatus) -like "Listening on port $port.*" } 20) "$($leader.Name) listens: '$(Get-PageText $leader $idStatus)'"
    Assert-Rig (Close-UnisonPage $leader) "$($leader.Name): the page closes"
    $panel = Open-Panel $leader
    [void](Test-Column $leader.Name 'as Leader' $panel @{ Rock = 'shared'; Folk = 'shared' })
    $items = Open-RowMenu $leader $panel 'Rock'
    Assert-Rig ($items.Count -gt 0 -and $null -eq (Get-ItemFlags $items $revert)) "$($leader.Name) as Leader: the menu on Rock opened and has no '$revert'"
    Close-Panel $leader

    Write-Rig '---- three followers, each with changes of its own in four mirrors and a renamed one'
    foreach ($follower in $followers) {
        Set-Follower $follower
        Assert-List $follower 'Rock' (Tracks 'Rock' (1..4)) 'Rock arrived' 30
        Assert-List $follower 'Folk' (Tracks 'Folk' (1..2)) 'Folk arrived' 30
        Start-Sleep -Seconds 2
        $rock = Find-Index $follower 'Rock'
        [void](Invoke-Driver $follower 'removeitems' @("$rock", '0', '1'))
        [void](Invoke-Driver $follower 'additems' @("$rock", '1', "0`t$(Mine 'rock')"))
        [void](Invoke-Driver $follower 'moveitem' @("$(Find-Index $follower 'Jazz')", '2', '0'))
        [void](Invoke-Driver $follower 'removeitems' @("$(Find-Index $follower 'Blues')", '1', '1'))
        [void](Invoke-Driver $follower 'additems' @("$(Find-Index $follower 'Soul')", 'end', "0`t$(Mine 'soul')"))
        [void](Invoke-Driver $follower 'rename' @("$(Find-Index $follower 'Folk')", 'Folk mine'))
    }
    $rockMine = @((Tracks 'Rock' 2)) + @((Mine 'rock')) + @((Tracks 'Rock' 3, 4))
    $soulMine = @((Tracks 'Soul' (1..3))) + @((Mine 'soul'))
    foreach ($follower in $followers) {
        Assert-List $follower 'Rock' $rockMine 'Rock keeps a removed and an added track'
        Assert-List $follower 'Jazz' (Tracks 'Jazz' 3, 1, 2) 'Jazz keeps my order'
        Assert-List $follower 'Blues' (Tracks 'Blues' 1, 3) 'Blues keeps a removed track out'
        Assert-List $follower 'Soul' $soulMine 'Soul keeps an added track'
        Assert-List $follower 'Folk' (Tracks 'Folk' (1..2)) 'the renamed Folk was put back'
        $copy = Get-List $follower 'Folk mine'
        Assert-Rig ($copy -and -not $copy.Mirror) "$($follower.Name): the rename was kept as the playlist 'Folk mine' of its own"
        [void](Invoke-Driver $follower 'console' @('clear'))
    }

    foreach ($follower in $followers) {
        $label = $follower.Name
        Write-Rig "---- $label, the menu"
        $panel = Open-Panel $follower
        Assert-Rig ($panel -ne [IntPtr]::Zero) "${label}: the Unison Playlist Manager opens"
        [void](Test-Column $label 'with changes' $panel @{ Rock = 'edited'; Jazz = 'edited'; Blues = 'edited'; Soul = 'edited'; Pop = 'synced'; Folk = 'synced'; Mine = ''; 'Folk mine' = '' })
        Save-Screen "$label-1-edited"

        foreach ($name in @('Pop', 'Folk', 'Mine', 'Folk mine')) {
            $items = Open-RowMenu $follower $panel $name
            Assert-Rig (Test-Offered $items $false) "${label}: '$revert' is in the menu on '$name' and greyed ($(Get-ItemFlags $items $revert))"
            Close-Menus
        }
        $list = [RevertProbe]::Bounds([RevertProbe]::Child($panel, 'libPPUI:CListControl'))
        $items = Open-Menu $follower $panel 'the empty area' ([int]$list[0] + 40) ([int]$list[3] - 20)
        Assert-Rig (Test-Offered $items $false) "${label}: '$revert' is in the menu on the empty area and greyed ($(Get-ItemFlags $items $revert))"
        Close-Menus

        $items = Open-RowMenu $follower $panel 'Rock'
        Save-Screen "$label-2-menu-on-rock"
        $create = Get-ItemPlace $items 'Create new <tab> Ctrl+N'
        $place = Get-ItemPlace $items $revert
        $between = @($items | Where-Object { $_ -match "^$($create + 1): \[\] separator" })
        Assert-Rig ($create -ge 0 -and $place -eq $create + 2 -and $between.Count -eq 1) "${label}: '$revert' follows Create new after a line (Create new at $create, '$revert' at $place)"
        Assert-Rig (Test-Offered $items $true) "${label}: '$revert' is offered on the edited Rock ($(Get-ItemFlags $items $revert))"
        Assert-Rig (Invoke-MenuItem $revert) "${label}: '$revert' chosen on Rock"
        Assert-List $follower 'Rock' (Tracks 'Rock' (1..4)) 'Rock is the leader''s Rock again'
        [void](Test-Column $label 'after Rock was reverted' $panel @{ Rock = 'synced'; Jazz = 'edited'; Blues = 'edited'; Soul = 'edited'; Pop = 'synced' })
        Assert-List $follower 'Jazz' (Tracks 'Jazz' 3, 1, 2) 'Jazz still has my order'
        Assert-List $follower 'Blues' (Tracks 'Blues' 1, 3) 'Blues still keeps its track out'
        Assert-List $follower 'Soul' $soulMine 'Soul still has my track'
        Assert-Backup $follower 1 @{ Rock = $rockMine } 'the backup holds Rock only, as it was before the revert'
        $lines = Get-ConsoleLines $follower
        $said = @($lines | Where-Object { $_ -like '*reverting "Rock" to the leader''s playlist, after a backup*' })
        Assert-Rig ($said.Count -eq 1) "${label}: the console says it reverts Rock ($(@($lines | Where-Object { $_ -like '*revert*' }) -join ' | '))"
        Save-Screen "$label-3-rock-reverted"

        Write-Rig "---- $label, three selected: two edited and one synced"
        Assert-Rig (Select-Rows $follower $panel @('Jazz', 'Blues', 'Pop')) "${label}: Jazz, Blues and Pop selected"
        $items = Open-RowMenu $follower $panel 'Blues'
        Assert-Rig ((Get-ItemFlags $items 'Activate <tab> Enter') -match 'grayed') "${label}: Activate is greyed with three selected, so the selection held"
        Assert-Rig (Test-Offered $items $true) "${label}: '$revert' is offered with Jazz, Blues and Pop selected ($(Get-ItemFlags $items $revert))"
        Assert-Rig (Invoke-MenuItem $revert) "${label}: '$revert' chosen with three selected"
        Assert-List $follower 'Jazz' (Tracks 'Jazz' (1..3)) 'Jazz is the leader''s Jazz again'
        Assert-List $follower 'Blues' (Tracks 'Blues' (1..3)) 'Blues is the leader''s Blues again'
        Assert-List $follower 'Pop' (Tracks 'Pop' (1..2)) 'Pop is as it was'
        Assert-Stays $follower 'Soul' $soulMine 'Soul, not selected, keeps my track'
        [void](Test-Column $label 'after Jazz and Blues were reverted' $panel @{ Rock = 'synced'; Jazz = 'synced'; Blues = 'synced'; Pop = 'synced'; Soul = 'edited' })
        Assert-Backup $follower 2 @{ Jazz = [string[]](Tracks 'Jazz' 3, 1, 2); Blues = [string[]](Tracks 'Blues' 1, 3) } 'the second backup holds Jazz and Blues only, as they were'
        $lines = Get-ConsoleLines $follower
        $said = @($lines | Where-Object { $_ -like '*reverting "Jazz", "Blues" to the leader''s playlists, after a backup*' })
        Assert-Rig ($said.Count -eq 1) "${label}: the console says it reverts Jazz and Blues ($(@($lines | Where-Object { $_ -like '*revert*' }) -join ' | '))"
        $copies = @((Get-Snapshot $follower) | Where-Object { $_.Name -like '*(local*' })
        Assert-Rig ($copies.Count -eq 0) "${label}: no local copy was made ($(@($copies | ForEach-Object { $_.Name }) -join ', '))"
        Save-Screen "$label-4-three-reverted"
        Close-Panel $follower
    }

    Write-Rig '---- the leader changes Rock and Jazz; the reverted mirrors follow it exactly'
    [void](Invoke-Driver $leader 'additems' @("$(Find-Index $leader 'Rock')", 'end', "0`t$(@(Tracks 'Rock' 5)[0])"))
    [void](Invoke-Driver $leader 'removeitems' @("$(Find-Index $leader 'Jazz')", '1', '1'))
    foreach ($follower in $followers) {
        Assert-List $follower 'Rock' (Tracks 'Rock' (1..5)) 'Rock took the leader''s new track'
        Assert-List $follower 'Jazz' (Tracks 'Jazz' 1, 3) 'Jazz took the leader''s removal'
    }

    Write-Rig '---- a change made after a revert is kept in the mirror again'
    foreach ($follower in $followers) {
        [void](Invoke-Driver $follower 'removeitems' @("$(Find-Index $follower 'Rock')", '0', '1'))
        Assert-List $follower 'Rock' (Tracks 'Rock' (2..5)) 'Rock keeps the track I removed out'
        $panel = Open-Panel $follower
        [void](Test-Column $follower.Name 'after another change to Rock' $panel @{ Rock = 'edited'; Jazz = 'synced' })
        Close-Panel $follower
        $copies = @((Get-Snapshot $follower) | Where-Object { $_.Name -like '*(local*' })
        Assert-Rig ($copies.Count -eq 0) "$($follower.Name): still no local copy ($(@($copies | ForEach-Object { $_.Name }) -join ', '))"
    }

    Write-Rig '---- the leader closes; Soul is reverted while the leader cannot be reached'
    $stopped = Stop-Rig $leader
    Assert-Rig $stopped.Clean "$($leader.Name) closes cleanly ($($stopped.Milliseconds) ms)"
    foreach ($follower in $followers) {
        $label = $follower.Name
        $panel = Open-Panel $follower
        [void](Test-Column $label 'with the leader closed' $panel @{ Soul = 'offline'; Rock = 'offline'; Pop = 'offline' })
        $items = Open-RowMenu $follower $panel 'Pop'
        Assert-Rig (Test-Offered $items $false) "${label}: '$revert' is greyed on the offline Pop, which has no changes ($(Get-ItemFlags $items $revert))"
        Close-Menus
        $items = Open-RowMenu $follower $panel 'Soul'
        Assert-Rig (Test-Offered $items $true) "${label}: '$revert' is offered on the offline Soul, which has a change ($(Get-ItemFlags $items $revert))"
        Assert-Rig (Invoke-MenuItem $revert) "${label}: '$revert' chosen on the offline Soul"
        Assert-Backup $follower 3 @{ Soul = $soulMine } 'the third backup holds Soul as it was'
        Assert-Stays $follower 'Soul' $soulMine 'Soul waits for the leader as it is'
        Save-Screen "$label-5-offline-revert"
        Close-Panel $follower
    }
    Assert-Rig ((Start-Rig $leader) -ge 0) "$($leader.Name) started again"
    Assert-Rig (Open-UnisonPage $leader) "$($leader.Name): the page opens"
    Assert-Rig (Wait-RigUntil { (Get-PageText $leader $idStatus) -like "Listening on port $port.*" } 20) "$($leader.Name) listens again: '$(Get-PageText $leader $idStatus)'"
    Assert-Rig (Close-UnisonPage $leader) "$($leader.Name): the page closes"
    foreach ($follower in $followers) {
        Assert-List $follower 'Soul' (Tracks 'Soul' (1..3)) 'Soul is the leader''s Soul once the leader is back' 60
        Assert-List $follower 'Rock' (Tracks 'Rock' (2..5)) 'Rock still keeps the track I removed out'
        $panel = Open-Panel $follower
        [void](Test-Column $follower.Name 'with the leader back' $panel @{ Soul = 'synced'; Rock = 'edited'; Jazz = 'synced' })
        Close-Panel $follower
    }

    Write-Rig '---- a follower switched Off: no Revert to leader'
    Assert-Rig (Open-UnisonPage $one) "$($one.Name): the page opens"
    Assert-Rig ((Set-PageChoice $one $idRole 0) -and (Push-RigApply $one)) "$($one.Name): Off applied"
    Assert-Rig (Close-UnisonPage $one) "$($one.Name): the page closes"
    $panel = Open-Panel $one
    $items = Open-RowMenu $one $panel 'Rock'
    Assert-Rig ($items.Count -gt 0 -and $null -eq (Get-ItemFlags $items $revert)) "$($one.Name) while Off: the menu on Rock opened and has no '$revert'"
    Close-Panel $one
    Assert-List $one 'Rock' (Tracks 'Rock' (2..5)) 'switching Off left Rock as it was'

    foreach ($rig in $all) {
        $stopped = Stop-Rig $rig
        Assert-Rig $stopped.Clean "$($rig.Name) closes cleanly ($($stopped.Milliseconds) ms, exit code $($stopped.ExitCode))"
        Assert-Rig ((Get-RigCrashReports $rig).Count -eq 0) "$($rig.Name): no crash report"
    }
} catch {
    Assert-Rig $false "revert stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'revert-stopped.png')
} finally {
    Close-Menus
    foreach ($rig in $all) { Stop-RigHard $rig }
    Complete-RigRun $Out
}

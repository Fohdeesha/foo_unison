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
$mirrorProperty = '9B526E5C-C5B7-4FE6-B2E7-C4DDFC882998'
$cache = Join-Path $root 'cache'
$bin = Join-Path $root 'build\bin'
$port = 48264

$probeCode = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public static class DragProbe {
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
    [DllImport("user32.dll")] static extern void mouse_event(uint flags, uint x, uint y, uint data, UIntPtr extra);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern bool MoveWindow(IntPtr window, int x, int y, int width, int height, bool repaint);
    [DllImport("oleacc.dll")] static extern int AccessibleObjectFromWindow(IntPtr window, uint id, ref Guid iid, [MarshalAs(UnmanagedType.IUnknown)] out object result);

    static string ClassOf(IntPtr window) { var text = new StringBuilder(256); GetClassName(window, text, text.Capacity); return text.ToString(); }
    static string TextOf(IntPtr window) { var text = new StringBuilder(512); GetWindowText(window, text, text.Capacity); return text.ToString(); }
    static uint OwnerOf(IntPtr window) { uint owner; GetWindowThreadProcessId(window, out owner); return owner; }

    public static IntPtr MainWindow(uint process) {
        IntPtr result = IntPtr.Zero;
        EnumWindows((window, p) => {
            uint owner;
            GetWindowThreadProcessId(window, out owner);
            if (owner == process && IsWindowVisible(window) && ClassOf(window) == "{97E27FAA-C0B3-4b8e-A693-ED7881E99FC1}") { result = window; return false; }
            return true;
        }, IntPtr.Zero);
        return result;
    }

    public static List<IntPtr> Descendants(IntPtr parent) {
        var found = new List<IntPtr>();
        EnumChildWindows(parent, (child, p) => { if (IsWindowVisible(child)) found.Add(child); return true; }, IntPtr.Zero);
        return found;
    }

    public static string Describe(IntPtr window) {
        Rect rect;
        GetWindowRect(window, out rect);
        return string.Format("{0:X} class={1} text=[{2}] rect={3},{4},{5},{6} accchildren={7}", window.ToInt64(), ClassOf(window), TextOf(window), rect.Left, rect.Top, rect.Right, rect.Bottom, ChildCount(window));
    }

    static Accessibility.IAccessible Accessible(IntPtr window) {
        Guid iid = new Guid("618736E0-3C3D-11CF-810C-00AA00389B71");
        object found;
        if (AccessibleObjectFromWindow(window, 0xFFFFFFFC, ref iid, out found) != 0 || found == null) return null;
        return found as Accessibility.IAccessible;
    }

    public static int ChildCount(IntPtr window) {
        try { var accessible = Accessible(window); return accessible == null ? -1 : accessible.accChildCount; } catch { return -2; }
    }

    public static List<string> Rows(IntPtr list) {
        var rows = new List<string>();
        Accessibility.IAccessible accessible;
        try { accessible = Accessible(list); } catch { return rows; }
        if (accessible == null) return rows;
        int count = 0;
        try { count = accessible.accChildCount; } catch { return rows; }
        for (int i = 1; i <= count; ++i) {
            string name = "", description = "", state = "";
            int left = 0, top = 0, width = 0, height = 0;
            try { name = accessible.get_accName(i) ?? ""; } catch { }
            try { description = accessible.get_accDescription(i) ?? ""; } catch { }
            try { state = Convert.ToString(accessible.get_accState(i)); } catch { }
            try { accessible.accLocation(out left, out top, out width, out height, i); } catch { }
            rows.Add(name.Replace("\t", " ") + "\t" + description.Replace("\t", " ") + "\t" + left + "," + top + "," + width + "," + height + "\t" + state);
        }
        return rows;
    }

    public static void Place(IntPtr window, int x, int y, int width, int height) { ShowWindow(window, 9); MoveWindow(window, x, y, width, height, true); }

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

    static void MoveTo(int x, int y) {
        SetCursorPos(x, y);
        mouse_event(0x0001, 0, 0, 0, UIntPtr.Zero);
    }

    public static string Click(IntPtr window, int x, int y) {
        if (GetForegroundWindow() != window) return "the window is not in front: " + Foreground();
        if (!Over(window, x, y)) return "the point is not over the window";
        MoveTo(x, y);
        Thread.Sleep(150);
        mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
        Thread.Sleep(80);
        mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
        return "";
    }

    public static string Drag(IntPtr window, int x1, int y1, int x2, int y2) {
        if (GetForegroundWindow() != window) return "the window is not in front: " + Foreground();
        if (!Over(window, x1, y1)) return "the start point is not over the window";
        if (!Over(window, x2, y2)) return "the end point is not over the window";
        MoveTo(x1, y1);
        Thread.Sleep(200);
        mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
        Thread.Sleep(250);
        int direction = y2 > y1 ? 1 : -1;
        for (int i = 1; i <= 6; i++) { MoveTo(x1, y1 + direction * i * 2); Thread.Sleep(50); }
        int startY = y1 + direction * 12;
        const int steps = 24;
        for (int i = 1; i <= steps; i++) { MoveTo(x1 + (x2 - x1) * i / steps, startY + (y2 - startY) * i / steps); Thread.Sleep(50); }
        Thread.Sleep(500);
        mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
        Thread.Sleep(500);
        return "";
    }
}
'@
if (-not ('DragProbe' -as [type])) { Add-Type -TypeDefinition $probeCode -ReferencedAssemblies 'Accessibility' }

function Note($text) { Write-Rig "note: $text" }

function Save-Screen([string]$name) {
    Start-Sleep -Milliseconds 400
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

$script:ownNames = @('Own')

function Same($list, [string[]]$expected) {
    return ($list -and ($list.Mirror -ne ($script:ownNames -ccontains $list.Name)) -and (($list.Paths -join '|') -ceq ($expected -join '|')))
}

function Seen($list) {
    if (-not $list) { return 'missing' }
    return "$(Short $list.Paths)$(if (-not $list.Mirror) { ' (not a mirror)' })"
}

function Assert-List($rig, [string]$name, [string[]]$expected, [string]$what, [double]$timeout = 20) {
    $same = Wait-RigUntil { Same (Get-List $rig $name) $expected } $timeout
    Assert-Rig $same "$($rig.Name): $what ($(Seen (Get-List $rig $name)))"
}

function Assert-Stays($rig, [string]$name, [string[]]$expected, [string]$what, [double]$seconds = 7) {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $changed = $null
    while ($watch.Elapsed.TotalSeconds -lt $seconds) {
        $list = Get-List $rig $name
        if (-not (Same $list $expected)) { $changed = "after $([int]$watch.ElapsedMilliseconds) ms: $(Seen $list)"; break }
        Start-Sleep -Milliseconds 300
    }
    $list = Get-List $rig $name
    Assert-Rig ((-not $changed) -and (Same $list $expected)) "$($rig.Name): $what ($(if ($changed) { "changed $changed, now $(Seen $list)" } else { Seen $list }))"
}

function Find-Index($rig, [string]$name) {
    $list = Get-List $rig $name
    if (-not $list) { throw "no playlist $name on $($rig.Name)" }
    return $list.Index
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

function Get-Main($rig) {
    return [DragProbe]::MainWindow([uint32]$rig.Process.Id)
}

function Show-Main($rig) {
    $main = Get-Main $rig
    if ($main -eq [IntPtr]::Zero) { return $main }
    $area = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    [DragProbe]::Place($main, $area.Left + 40, $area.Top + 20, [Math]::Min(1100, $area.Width - 80), [Math]::Min(820, $area.Height - 40))
    Start-Sleep -Milliseconds 500
    [void][DragProbe]::Front($main)
    return $main
}

function Read-Rows($window) {
    return , @([DragProbe]::Rows($window) | ForEach-Object {
        $p = $_ -split "`t"
        $where = @($p[2] -split ',' | ForEach-Object { [int]$_ })
        [pscustomobject]@{ Name = $p[0]; Description = $p[1]; Left = $where[0]; Top = $where[1]; Width = $where[2]; Height = $where[3]; State = $p[3]; Text = "$($p[0]) $($p[1])" }
    })
}

function Find-Row($rows, [string]$label) {
    $found = @($rows | Where-Object { $_.Height -gt 0 -and $_.Text -match "(^|[^0-9A-Za-z])$([regex]::Escape($label))([^0-9A-Za-z]|$)" })
    if ($found.Count -eq 0) { return $null }
    return $found[0]
}

function Find-PlaylistView($rig, $main, [string[]]$labels, [bool]$describe) {
    foreach ($window in [DragProbe]::Descendants($main)) {
        if ($describe) { Note "$($rig.Name) child: $([DragProbe]::Describe($window))" }
        $rows = Read-Rows $window
        if ($rows.Count -lt $labels.Count) { continue }
        $missing = @($labels | Where-Object { -not (Find-Row $rows $_) })
        if ($missing.Count -eq 0) { return $window }
    }
    return [IntPtr]::Zero
}

function Get-Labels([string[]]$paths) {
    return , @($paths | ForEach-Object { [IO.Path]::GetFileNameWithoutExtension($_) })
}

$script:described = @{}

function Invoke-Drag($rig, [string]$name, [string]$label, [string]$onto, [string]$side, [string[]]$expected, [string]$what, [bool]$selectFirst = $true) {
    $index = Find-Index $rig $name
    [void](Invoke-Driver $rig 'activate' @("$index"))
    Start-Sleep -Milliseconds 600
    $main = Show-Main $rig
    if ($main -eq [IntPtr]::Zero) { Assert-Rig $false "$($rig.Name): no main window to drag in"; return }
    $before = Get-List $rig $name
    $labels = Get-Labels $before.Paths
    $describe = -not $script:described.ContainsKey($rig.Name)
    $view = Find-PlaylistView $rig $main $labels $describe
    $script:described[$rig.Name] = $true
    if ($view -eq [IntPtr]::Zero) { Assert-Rig $false "$($rig.Name): found the playlist view showing $name"; Save-Screen "$($rig.Name)-no-view-$name"; return }
    $rows = Read-Rows $view
    if ($describe) {
        Note "$($rig.Name) playlist view: $([DragProbe]::Describe($view))"
        foreach ($row in $rows) { Note "$($rig.Name) row: [$($row.Name)] [$($row.Description)] at $($row.Left),$($row.Top),$($row.Width),$($row.Height) state $($row.State)" }
    }
    $from = Find-Row $rows $label
    $to = Find-Row $rows $onto
    if (-not $from -or -not $to) { Assert-Rig $false "$($rig.Name): rows '$label' and '$onto' found in the view of $name"; return }
    $x = $from.Left + [int]([Math]::Min(160, $from.Width / 3))
    $y1 = $from.Top + [int]($from.Height / 2)
    $y2 = if ($side -eq 'above') { $to.Top + [int]($to.Height / 4) } else { $to.Top + $to.Height + [int]($to.Height / 2) }
    [void](Invoke-Driver $rig 'console' @('clear'))
    [void][DragProbe]::Front($main)
    $selected = if ($selectFirst) { $label } else { $onto }
    $clicked = [DragProbe]::Click($main, $x, $(if ($selectFirst) { $y1 } else { $to.Top + [int]($to.Height / 2) }))
    Assert-Rig ($clicked -eq '') "$($rig.Name): clicked '$selected' in $name to select it$(if ($clicked) { ': ' + $clicked })"
    Start-Sleep -Milliseconds 900
    Save-Screen "$($rig.Name)-$name-$label-before"
    [void](Invoke-Driver $rig 'events' @('on'))
    [void][DragProbe]::Front($main)
    $sent = [DragProbe]::Drag($main, $x, $y1, $x, $y2)
    Assert-Rig ($sent -eq '') "$($rig.Name): dragged '$label' $side '$onto' in $name with the mouse ($x,$y1 to $x,$y2)$(if ($sent) { ': ' + $sent })"
    $dropped = Wait-RigUntil { Same (Get-List $rig $name) $expected } 4
    $events = Invoke-Driver $rig 'events'
    [void](Invoke-Driver $rig 'events' @('off'))
    Note "$($rig.Name) playlist events from the drag: $($events -join ' | ')"
    $marked = @((Read-Rows $view) | Where-Object { $_.Height -gt 0 -and $_.Name -ne 'Columns Header' -and ([int]$_.State -band 2) -ne 0 })
    Note "$($rig.Name) rows selected after the drag in ${name}: $(@($marked | ForEach-Object { $_.Name }) -join ' | ')"
    if ($selectFirst) {
        Assert-Rig $dropped "$($rig.Name): foobar2000 took the drag in $name ($(Seen (Get-List $rig $name)))"
    } else {
        Assert-Rig ($marked.Count -gt 1) "$($rig.Name): pressing on '$label', which was not selected, and dragging selected $($marked.Count) rows instead of moving it"
    }
    Save-Screen "$($rig.Name)-$name-$label-after"
    Assert-Stays $rig $name $expected "$what, and it stays that way"
    $copies = @((Get-Snapshot $rig) | Where-Object { $_.Name -like '*(local*' })
    Assert-Rig ($copies.Count -eq 0) "$($rig.Name): no local copy was made ($(@($copies | ForEach-Object { $_.Name }) -join ', '))"
    $lines = Get-ConsoleLines $rig
    Note "$($rig.Name) console after the drag in ${name}: $($lines -join ' | ')"
}

$all = @()
try {
    $leader = New-Instance 'drag-leader-1.6.20' 'foobar2000_v1.6.20.exe' 'Win32'
    $one = New-Instance 'drag-follower-1.6.20' 'foobar2000_v1.6.20.exe' 'Win32'
    $two = New-Instance 'drag-follower-2.26.3-x86' 'foobar2000_v2.26.3.exe' 'Win32'
    $three = New-Instance 'drag-follower-2.26.3-x64' 'foobar2000-x64_v2.26.3.exe' 'x64'
    $all = @($leader, $one, $two, $three)
    $followers = @($one, $two, $three)

    foreach ($name in @('Rock', 'Jazz', 'Blues', 'Pop', 'Soul')) { [void](Add-Playlist $leader $name (Tracks $name (1..6))) }
    Assert-Rig (Open-UnisonPage $leader) "$($leader.Name): the page opens"
    Assert-Rig ((Set-PageChoice $leader $idRole 1) -and (Set-PageText $leader $idPort "$port") -and (Push-RigApply $leader)) "$($leader.Name): Leader applied"
    Assert-Rig (Wait-RigUntil { (Get-PageText $leader $idStatus) -like "Listening on port $port.*" } 20) "$($leader.Name) listens: '$(Get-PageText $leader $idStatus)'"
    Assert-Rig (Close-UnisonPage $leader) "$($leader.Name): the page closes"

    Write-Rig '---- three followers; Jazz and Soul edited by a removal, Blues by an addition, Pop by a move'
    foreach ($follower in $followers) {
        [void](Add-Playlist $follower 'Own' (Tracks 'Own' (1..6)))
        Set-Follower $follower
        foreach ($name in @('Rock', 'Jazz', 'Blues', 'Pop', 'Soul')) { Assert-List $follower $name (Tracks $name (1..6)) "$name arrived" 30 }
        Start-Sleep -Seconds 2
        [void](Invoke-Driver $follower 'removeitems' @("$(Find-Index $follower 'Jazz')", '1', '1'))
        [void](Invoke-Driver $follower 'removeitems' @("$(Find-Index $follower 'Soul')", '1', '1'))
        [void](Invoke-Driver $follower 'additems' @("$(Find-Index $follower 'Blues')", 'end', "0`t$(Mine 'blues')"))
        [void](Invoke-Driver $follower 'moveitem' @("$(Find-Index $follower 'Pop')", '1', '0'))
    }
    $bluesMine = @((Tracks 'Blues' (1..6))) + @((Mine 'blues'))
    foreach ($follower in $followers) {
        Assert-Stays $follower 'Jazz' (Tracks 'Jazz' 1, 3, 4, 5, 6) 'Jazz keeps the track I removed out' 5
        Assert-Stays $follower 'Soul' (Tracks 'Soul' 1, 3, 4, 5, 6) 'Soul keeps the track I removed out' 1
        Assert-Stays $follower 'Blues' $bluesMine 'Blues keeps the track I added' 1
        Assert-Stays $follower 'Pop' (Tracks 'Pop' 2, 1, 3, 4, 5, 6) 'Pop keeps my order' 1
    }

    foreach ($follower in $followers) {
        Write-Rig "---- $($follower.Name): a move through the playlist interface in the edited Soul"
        [void](Invoke-Driver $follower 'moveitem' @("$(Find-Index $follower 'Soul')", '3', '0'))
        Assert-Stays $follower 'Soul' (Tracks 'Soul' 5, 1, 3, 4, 6) 'Soul keeps 05 moved to the top'

        Write-Rig "---- $($follower.Name): mouse drags in the playlist view"
        Invoke-Drag $follower 'Jazz' '05' '01' 'above' (Tracks 'Jazz' 1, 3, 4, 5, 6) 'Jazz is unchanged after a drag that started on a track that was not selected' $false
        Invoke-Drag $follower 'Rock' '05' '01' 'above' (Tracks 'Rock' 5, 1, 2, 3, 4, 6) 'the synced Rock keeps 05 dragged to the top'
        Invoke-Drag $follower 'Jazz' '05' '01' 'above' (Tracks 'Jazz' 5, 1, 3, 4, 6) 'Jazz, edited by a removal, keeps 05 dragged to the top'
        Invoke-Drag $follower 'Blues' '05' '01' 'above' (@((Tracks 'Blues' 5, 1, 2, 3, 4, 6)) + @((Mine 'blues'))) 'Blues, edited by an addition, keeps 05 dragged to the top'
        Invoke-Drag $follower 'Pop' '05' '02' 'above' (Tracks 'Pop' 5, 2, 1, 3, 4, 6) 'Pop, edited by a move, keeps 05 dragged to the top'
        Invoke-Drag $follower 'Rock' '06' '05' 'above' (Tracks 'Rock' 6, 5, 1, 2, 3, 4) 'Rock, now edited by the first drag, keeps 06 dragged to the top'
        Invoke-Drag $follower 'Jazz' '01' '06' 'below' (Tracks 'Jazz' 5, 3, 4, 6, 1) 'Jazz keeps 01 dragged to the bottom'
        Invoke-Drag $follower 'Soul' '06' '05' 'above' (Tracks 'Soul' 6, 5, 1, 3, 4) 'Soul, edited by a removal and a move, keeps 06 dragged to the top'
        Invoke-Drag $follower 'Own' '05' '01' 'above' (Tracks 'Own' 5, 1, 2, 3, 4, 6) 'my own playlist keeps 05 dragged to the top'
    }

    foreach ($rig in $all) {
        $stopped = Stop-Rig $rig
        Assert-Rig $stopped.Clean "$($rig.Name) closes cleanly ($($stopped.Milliseconds) ms, exit code $($stopped.ExitCode))"
        Assert-Rig ((Get-RigCrashReports $rig).Count -eq 0) "$($rig.Name): no crash report"
    }
} catch {
    Assert-Rig $false "drag stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'drag-stopped.png')
} finally {
    foreach ($rig in $all) { Stop-RigHard $rig }
    Complete-RigRun $Out
}

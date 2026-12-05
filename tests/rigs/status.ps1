#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$idRole = 1101
$idPort = 1103
$idStatus = 1106
$idMain = 1109
$idAddress = 1112
$idLook = 1401
$managerPage = 'EED88A59-2B3D-4C39-904A-2223C98BCD6B'
$panelTitle = 'Unison Playlist Manager'
$cache = Join-Path $root 'cache'
$bin = Join-Path $root 'build\bin'
$port = 48173

$probeCode = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public static class StatusProbe {
    delegate bool EnumProc(IntPtr window, IntPtr parameter);
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr parent, EnumProc callback, IntPtr parameter);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc callback, IntPtr parameter);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr window, StringBuilder text, int capacity);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessage(IntPtr window, uint message, IntPtr wParam, StringBuilder lParam);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr window, out Rect rect);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr window, int command);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr window);
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint attach, uint to, bool on);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [StructLayout(LayoutKind.Sequential)] public struct Point { public int X, Y; }
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Point point);
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr window, uint flags);
    [DllImport("oleacc.dll")] static extern int AccessibleObjectFromWindow(IntPtr window, uint id, ref Guid iid, [MarshalAs(UnmanagedType.IUnknown)] out object result);

    public static IntPtr Child(IntPtr parent, string className) {
        IntPtr result = IntPtr.Zero;
        EnumChildWindows(parent, (child, p) => {
            var name = new StringBuilder(256);
            GetClassName(child, name, name.Capacity);
            if (IsWindowVisible(child) && string.Equals(name.ToString(), className, StringComparison.Ordinal)) {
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

    public static bool Front(IntPtr window) {
        ShowWindow(window, 9);
        uint ignored;
        uint mine = GetCurrentThreadId();
        uint theirs = GetWindowThreadProcessId(GetForegroundWindow(), out ignored);
        AttachThreadInput(mine, theirs, true);
        BringWindowToTop(window);
        SetForegroundWindow(window);
        AttachThreadInput(mine, theirs, false);
        System.Threading.Thread.Sleep(150);
        return GetForegroundWindow() == window;
    }

    public static bool PointIn(IntPtr window, int x, int y) {
        IntPtr found = WindowFromPoint(new Point { X = x, Y = y });
        return found != IntPtr.Zero && GetAncestor(found, 2) == window;
    }

    public static void Hover(int x, int y) {
        SetCursorPos(x, y);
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

    public static List<string> Tooltips(uint process) {
        var texts = new List<string>();
        EnumWindows((window, p) => {
            uint owner;
            GetWindowThreadProcessId(window, out owner);
            if (owner != process || !IsWindowVisible(window)) return true;
            var name = new StringBuilder(256);
            GetClassName(window, name, name.Capacity);
            if (!name.ToString().StartsWith("tooltips_class32", StringComparison.Ordinal)) return true;
            var text = new StringBuilder(1024);
            SendMessage(window, 0x000D, (IntPtr)text.Capacity, text);
            texts.Add(text.ToString());
            return true;
        }, IntPtr.Zero);
        return texts;
    }
}
'@
if (-not ('StatusProbe' -as [type])) { Add-Type -TypeDefinition $probeCode -ReferencedAssemblies 'Accessibility' }

function Note($text) { Write-Rig "note: $text" }

function Save-Screen([string]$name) {
    Start-Sleep -Milliseconds 600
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

function Get-Playlists($rig) {
    $lines = Invoke-Driver $rig 'list'
    return , @($lines | Where-Object { $_.StartsWith("P`t") } | ForEach-Object { $p = $_ -split "`t"; [pscustomobject]@{ Index = [int]$p[1]; Name = $p[2]; Count = [int]$p[3] } })
}

function Find-Index($rig, [string]$name) {
    $found = @((Get-Playlists $rig) | Where-Object { $_.Name -ceq $name })
    if ($found.Count -eq 0) { return -1 }
    return $found[0].Index
}

function New-Playlist($rig, [string]$name, [string[]]$files) {
    $index = [int](Invoke-Driver $rig 'create' @($name))[0]
    $items = @($files | ForEach-Object { "0`tfile://D:\Music\Status\$_.flac" })
    if ($items.Count -gt 0) { [void](Invoke-Driver $rig 'additems' (@("$index", 'end') + $items)) }
    return $index
}

function Open-Panel($rig) {
    [void](Invoke-Driver $rig 'mainmenuname' @($panelTitle))
    $id = [uint32]$rig.Process.Id
    $script:panelWindow = [IntPtr]::Zero
    [void](Wait-RigUntil { $script:panelWindow = [RigWindows]::FindWindow($id, $panelTitle); $script:panelWindow -ne [IntPtr]::Zero } 10)
    return $script:panelWindow
}

function Close-Panel($rig) {
    [void][RigWindows]::CloseWindow([uint32]$rig.Process.Id, $panelTitle)
    Start-Sleep -Milliseconds 400
}

function Get-Rows($window) {
    $list = [StatusProbe]::Child($window, 'libPPUI:CListControl')
    if ($list -eq [IntPtr]::Zero) { return , @() }
    return , @([StatusProbe]::Rows($list) | ForEach-Object { $p = $_ -split "`t"; [pscustomobject]@{ Name = $p[0]; Description = $p[1]; Location = $p[2] } })
}

function Get-Sync($row) {
    foreach ($part in ($row.Description -split '; ')) {
        if ($part.StartsWith('Sync: ')) { return $part.Substring(6) }
    }
    return ''
}

function Show-Rows([string]$label, [string]$when, $window) {
    $rows = Get-Rows $window
    foreach ($row in $rows) { Note "$label $when row: [$($row.Name)] $($row.Description) at $($row.Location)" }
    return , $rows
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
    $rows = Show-Rows $label $when $window
    foreach ($key in $expected.Keys) {
        $row = @($rows | Where-Object { $_.Name -ceq $key })
        $seen = if ($row.Count -gt 0) { Get-Sync $row[0] } else { '(no row)' }
        Assert-Rig ($seen -ceq $expected[$key]) "$label ${when}: '$key' shows '$($expected[$key])' (seen '$seen')"
    }
    return $ok
}

function Show-Tooltip([string]$label, $rig, $window, [string]$name, [string]$shot) {
    $rows = Get-Rows $window
    $row = @($rows | Where-Object { $_.Name -ceq $name })
    if ($row.Count -eq 0) { Note "$label no row '$name' to hover"; return '' }
    $where = $row[0].Location -split ','
    $header = [StatusProbe]::Bounds([StatusProbe]::Child($window, 'SysHeader32'))
    $x = [int]$header[0] + 200 + 50 + 20
    $y = [int]$where[1] + [int]([int]$where[3] / 2)
    $front = [StatusProbe]::Front($window)
    if (-not $front -or -not [StatusProbe]::PointIn($window, $x, $y)) { Note "$label the panel is not in front at $x,$y before hovering $name (front $front)" }
    [StatusProbe]::Hover($x - 40, $y)
    Start-Sleep -Milliseconds 300
    [StatusProbe]::Hover($x, $y)
    Start-Sleep -Milliseconds 1500
    $texts = @([StatusProbe]::Tooltips([uint32]$rig.Process.Id))
    $text = ($texts | Where-Object { $_ -ne '' }) -join ' | '
    Note "$label tooltip over '$name': $text"
    Save-Screen $shot
    return $text
}

function Set-Look($rig, [int]$choice) {
    [void](Invoke-Driver $rig 'preferences' @($managerPage))
    $id = [uint32]$rig.Process.Id
    $open = Wait-RigUntil { [RigWindows]::FindControl($id, 'Preferences', $idLook) -ne [IntPtr]::Zero } 10
    if (-not $open) { return $false }
    $done = (Set-PageChoice $rig $idLook $choice) -and (Push-RigApply $rig)
    [void](Invoke-RigButton $rig 'Preferences' 'Cancel')
    [void](Wait-RigUntil { [RigWindows]::FindWindow($id, 'Preferences') -eq [IntPtr]::Zero } 5)
    return $done
}

$symbolSynced = [string][char]0x21C4
$symbolEdited = [string][char]0x270E
$symbolHeld = [string][char]0x26A0
$symbolOffline = [string][char]0x23F8
$symbolShared = [string][char]0x2191
$symbolNotShared = [string][char]0x2013

$all = @()
try {
    $leader = New-Instance 'status-leader-2.26.3-x64' 'foobar2000-x64_v2.26.3.exe' 'x64'
    $one = New-Instance 'status-follower-1.6.20' 'foobar2000_v1.6.20.exe' 'Win32'
    $two = New-Instance 'status-follower-2.26.3-x86' 'foobar2000_v2.26.3.exe' 'Win32'
    $all = @($leader, $one, $two)
    $followers = @($one, $two)

    [void](New-Playlist $leader 'Rock' @('r1', 'r2', 'r3'))
    [void](New-Playlist $leader 'Jazz' @('j1', 'j2'))
    [void](New-Playlist $leader 'Blues' @('b1', 'b2'))
    [void](New-Playlist $leader 'Pop' @('p1', 'p2'))
    [void](New-Playlist $leader 'Selection' @('s1'))
    $smart = New-Playlist $leader 'Smart' @()
    [void](Invoke-Driver $leader 'autoplaylist' @("$smart", 'ALL'))
    foreach ($follower in $followers) {
        [void](New-Playlist $follower 'Mine' @('m1'))
        [void](New-Playlist $follower 'Pop' @('own-pop'))
    }

    Write-Rig '---- the leader, its panel before and after it shares'
    $panel = Open-Panel $leader
    Assert-Rig ($panel -ne [IntPtr]::Zero) 'leader: the Unison Playlist Manager opens'
    [void](Test-Column 'leader' 'while Off' $panel @{ Rock = ''; Selection = ''; Smart = '' })
    Close-Panel $leader
    Assert-Rig (Open-UnisonPage $leader) 'leader: the page opens'
    Assert-Rig ((Set-PageChoice $leader $idRole 1) -and (Set-PageText $leader $idPort "$port") -and (Push-RigApply $leader)) 'leader: Leader applied'
    Assert-Rig (Wait-RigUntil { (Get-PageText $leader $idStatus) -like "Listening on port $port.*" } 20) "leader listens: '$(Get-PageText $leader $idStatus)'"
    Assert-Rig (Close-UnisonPage $leader) 'leader: the page closes'
    $panel = Open-Panel $leader
    [void](Test-Column 'leader' 'as Leader' $panel @{ Rock = 'shared'; Jazz = 'shared'; Blues = 'shared'; Pop = 'shared'; Selection = 'not shared'; Smart = 'not shared' })
    [void](Show-Tooltip 'leader' $leader $panel 'Selection' 'leader-1-tooltip-selection')
    [void](Show-Tooltip 'leader' $leader $panel 'Smart' 'leader-2-tooltip-smart')
    Assert-Rig (Set-Look $leader 1) 'leader: symbols chosen on the Unison Playlist Manager page'
    [void](Test-Column 'leader' 'with symbols' $panel @{ Rock = $symbolShared; Selection = $symbolNotShared; Smart = $symbolNotShared })
    [void][StatusProbe]::Front($panel)
    Save-Screen 'leader-3-symbols'
    Assert-Rig (Set-Look $leader 0) 'leader: words chosen again'
    [void](Test-Column 'leader' 'with words again' $panel @{ Rock = 'shared'; Smart = 'not shared' })
    Close-Panel $leader

    foreach ($follower in $followers) {
        $label = $follower.Name
        Assert-Rig (Open-UnisonPage $follower) "${label}: the page opens"
        $done = Set-PageChoice $follower $idRole 2
        Start-Sleep -Seconds 3
        $done = (Set-PageChoice $follower $idMain 0) -and (Set-PageText $follower $idAddress "127.0.0.1:$port") -and $done
        Assert-Rig ($done -and (Push-RigApply $follower)) "${label}: Follower applied"
        Assert-Rig (Wait-RigUntil { (Get-PageText $follower $idStatus) -like 'Connected to *' } 30) "$label follows: '$(Get-PageText $follower $idStatus)'"
        Assert-Rig (Close-UnisonPage $follower) "${label}: the page closes"
        Assert-Rig (Wait-RigUntil { (Find-Index $follower 'Rock') -ge 0 -and (Find-Index $follower 'Jazz') -ge 0 -and (Find-Index $follower 'Blues') -ge 0 } 30) "${label}: the mirrors arrived"
        Start-Sleep -Seconds 2
        $rock = Find-Index $follower 'Rock'
        [void](Invoke-Driver $follower 'removeitems' @("$rock", '0', '1'))
        $jazz = Find-Index $follower 'Jazz'
        Note "${label}: lock on Jazz: $((Invoke-Driver $follower 'probelock' @("$jazz", 'Status probe'))[0])"
        Start-Sleep -Seconds 4

        Write-Rig "---- $label, words"
        $panel = Open-Panel $follower
        Assert-Rig ($panel -ne [IntPtr]::Zero) "${label}: the Unison Playlist Manager opens"
        [void](Test-Column $label 'with words' $panel @{ Mine = ''; Pop = 'decision'; Rock = 'edited'; Jazz = 'held'; Blues = 'synced' })
        [void][StatusProbe]::Front($panel)
        Save-Screen "$label-1-words"
        $text = Show-Tooltip $label $follower $panel 'Rock' "$label-2-tooltip-rock"
        Assert-Rig ($text -like '*1 removed here*') "${label}: the tooltip over Rock says what was changed here ('$text')"
        [void](Show-Tooltip $label $follower $panel 'Jazz' "$label-3-tooltip-jazz")
        [void](Show-Tooltip $label $follower $panel 'Pop' "$label-4-tooltip-pop")
        [void](Show-Tooltip $label $follower $panel 'Blues' "$label-5-tooltip-blues")

        Write-Rig "---- $label, symbols"
        Assert-Rig (Set-Look $follower 1) "${label}: symbols chosen"
        [void](Test-Column $label 'with symbols' $panel @{ Mine = ''; Pop = '?'; Rock = $symbolEdited; Jazz = $symbolHeld; Blues = $symbolSynced })
        [void][StatusProbe]::Front($panel)
        Save-Screen "$label-6-symbols"
        $text = Show-Tooltip $label $follower $panel 'Rock' "$label-7-tooltip-rock-symbol"
        Assert-Rig ($text -like '*1 removed here*') "${label}: the symbol has the same tooltip ('$text')"
        [void](Invoke-Driver $follower 'probeunlock' @("$jazz"))
        [void](Test-Column $label 'after Jazz was unlocked' $panel @{ Jazz = $symbolSynced })
        Assert-Rig (Set-Look $follower 0) "${label}: words chosen again"
        [void](Test-Column $label 'with words again' $panel @{ Jazz = 'synced'; Rock = 'edited' })
        Close-Panel $follower
    }

    Write-Rig '---- the leader closes, the followers go offline'
    $stopped = Stop-Rig $leader
    Assert-Rig $stopped.Clean "leader closes cleanly ($($stopped.Milliseconds) ms)"
    foreach ($follower in $followers) {
        $label = $follower.Name
        $panel = Open-Panel $follower
        [void](Test-Column $label 'with the leader closed' $panel @{ Mine = ''; Pop = 'decision'; Rock = 'offline'; Jazz = 'offline'; Blues = 'offline' })
        [void][StatusProbe]::Front($panel)
        Save-Screen "$label-8-offline"
        $text = Show-Tooltip $label $follower $panel 'Rock' "$label-9-tooltip-offline"
        Assert-Rig ($text -like '*cannot be reached*1 removed here*') "${label}: the offline tooltip keeps the change count ('$text')"
        Assert-Rig (Set-Look $follower 1) "${label}: symbols chosen while offline"
        [void](Test-Column $label 'offline with symbols' $panel @{ Mine = ''; Pop = '?'; Rock = $symbolOffline; Blues = $symbolOffline })
        [void][StatusProbe]::Front($panel)
        Save-Screen "$label-10-offline-symbols"
        Assert-Rig (Set-Look $follower 0) "${label}: words chosen again while offline"
        Close-Panel $follower
    }

    foreach ($rig in @($one, $two)) {
        $stopped = Stop-Rig $rig
        Assert-Rig $stopped.Clean "$($rig.Name) closes cleanly ($($stopped.Milliseconds) ms, exit code $($stopped.ExitCode))"
    }
    foreach ($rig in $all) { Assert-Rig ((Get-RigCrashReports $rig).Count -eq 0) "$($rig.Name): no crash report" }
} catch {
    Assert-Rig $false "status stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'status-stopped.png')
} finally {
    foreach ($rig in $all) { Stop-RigHard $rig }
    Complete-RigRun $Out
}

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
    [DllImport("user32.dll")] static extern bool PrintWindow(IntPtr window, IntPtr device, uint flags);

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

    public static bool ClickButtonAnywhere(uint process, string buttonText) {
        foreach (var window in TopLevel(process)) {
            var button = FindChild(window, "Button", buttonText);
            if (button == IntPtr.Zero || !IsWindowEnabled(button)) continue;
            PostMessage(button, 0x00F5, IntPtr.Zero, IntPtr.Zero);
            return true;
        }
        return false;
    }

    public static bool ClickButton(uint process, string titlePart, string buttonText) {
        var window = FindWindow(process, titlePart);
        if (window == IntPtr.Zero) return false;
        var button = FindChild(window, "Button", buttonText);
        if (button == IntPtr.Zero || !IsWindowEnabled(button)) return false;
        PostMessage(button, 0x00F5, IntPtr.Zero, IntPtr.Zero);
        return true;
    }

    public static IntPtr FindAnyWindow(string titlePart) {
        IntPtr result = IntPtr.Zero;
        EnumWindows((window, parameter) => {
            if (IsWindowVisible(window) && Text(window).IndexOf(titlePart, StringComparison.OrdinalIgnoreCase) >= 0) {
                result = window;
                return false;
            }
            return true;
        }, IntPtr.Zero);
        return result;
    }

    public static List<string> DescribeAny(string titlePart) {
        var lines = new List<string>();
        var window = FindAnyWindow(titlePart);
        if (window == IntPtr.Zero) return lines;
        uint owner;
        GetWindowThreadProcessId(window, out owner);
        lines.Add("window class=" + Class(window) + " title=[" + Text(window) + "] process=" + owner);
        foreach (var child in Children(window)) lines.Add("  child class=" + Class(child) + " text=[" + Text(child) + "] visible=" + IsWindowVisible(child));
        return lines;
    }

    public static List<string> DescribeAll(string titlePart) {
        var lines = new List<string>();
        EnumWindows((window, parameter) => {
            if (IsWindowVisible(window) && Text(window).IndexOf(titlePart, StringComparison.OrdinalIgnoreCase) >= 0) {
                var text = new StringBuilder("window [" + Text(window) + "]");
                foreach (var child in Children(window)) {
                    var childText = Text(child);
                    if (childText.Length > 0) text.Append(" | " + childText);
                }
                lines.Add(text.ToString());
            }
            return true;
        }, IntPtr.Zero);
        return lines;
    }

    public static bool ClickAnyButton(string titlePart, string buttonText) {
        var window = FindAnyWindow(titlePart);
        if (window == IntPtr.Zero) return false;
        var button = FindChild(window, "Button", buttonText);
        if (button == IntPtr.Zero || !IsWindowEnabled(button)) return false;
        PostMessage(button, 0x00F5, IntPtr.Zero, IntPtr.Zero);
        return true;
    }

    public static bool CloseAnyWindow(string titlePart) {
        var window = FindAnyWindow(titlePart);
        if (window == IntPtr.Zero) return false;
        return PostMessage(window, 0x0010, IntPtr.Zero, IntPtr.Zero);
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

    public static bool ReplaceControlText(uint process, string titlePart, int id, string text) {
        var control = FindControl(process, titlePart, id);
        if (control == IntPtr.Zero || !IsWindowEnabled(control)) return false;
        SendMessage(control, 0x00B1, IntPtr.Zero, new IntPtr(-1));
        SendMessage(control, 0x00C2, new IntPtr(1), text);
        return true;
    }

    public static uint WindowProcess(IntPtr window) {
        uint owner;
        GetWindowThreadProcessId(window, out owner);
        return owner;
    }

    public static bool ClickAnyControl(string titlePart, int id) {
        var window = FindAnyWindow(titlePart);
        if (window == IntPtr.Zero) return false;
        foreach (var child in Children(window)) {
            if (GetDlgCtrlID(child) != id || !IsWindowVisible(child) || !IsWindowEnabled(child)) continue;
            SendMessage(child, 0x00F5, IntPtr.Zero, IntPtr.Zero);
            return true;
        }
        return false;
    }

    public static int SetAnyFileName(string titlePart, string text) {
        return SetFileNameIn(FindAnyWindow(titlePart), text);
    }

    public static int SetFileName(uint process, string titlePart, string text) {
        return SetFileNameIn(FindWindow(process, titlePart), text);
    }

    static int SetFileNameIn(IntPtr window, string text) {
        if (window == IntPtr.Zero) return 0;
        int set = 0;
        foreach (var child in Children(window)) {
            if (GetDlgCtrlID(child) != 1148 || !IsWindowVisible(child)) continue;
            SendMessage(child, 0x000C, IntPtr.Zero, text);
            ++set;
            foreach (var inner in Children(child)) {
                if (Class(inner) != "Edit") continue;
                SendMessage(inner, 0x000C, IntPtr.Zero, text);
                ++set;
            }
        }
        return set;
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

    public static bool SelectChoice(uint process, string titlePart, int id, int index) {
        var control = FindControl(process, titlePart, id);
        if (control == IntPtr.Zero || !IsWindowEnabled(control)) return false;
        SendMessage(control, 0x014E, new IntPtr(index), IntPtr.Zero);
        SendMessage(GetParent(control), 0x0111, new IntPtr((id & 0xFFFF) | (1 << 16)), control);
        return true;
    }

    public static int SelectedChoice(uint process, string titlePart, int id) {
        var control = FindControl(process, titlePart, id);
        if (control == IntPtr.Zero) return -2;
        return (int)SendMessage(control, 0x0147, IntPtr.Zero, IntPtr.Zero).ToInt64();
    }

    public static int ChoiceCount(uint process, string titlePart, int id) {
        var control = FindControl(process, titlePart, id);
        if (control == IntPtr.Zero) return -1;
        return (int)SendMessage(control, 0x0146, IntPtr.Zero, IntPtr.Zero).ToInt64();
    }

    public static bool SelectListItem(uint process, string titlePart, int id, int index) {
        var control = FindControl(process, titlePart, id);
        if (control == IntPtr.Zero) return false;
        SendMessage(control, 0x0186, new IntPtr(index), IntPtr.Zero);
        SendMessage(GetParent(control), 0x0111, new IntPtr((id & 0xFFFF) | (1 << 16)), control);
        return true;
    }

    public static int ListCount(uint process, string titlePart, int id) {
        var control = FindControl(process, titlePart, id);
        if (control == IntPtr.Zero) return -1;
        return (int)SendMessage(control, 0x018B, IntPtr.Zero, IntPtr.Zero).ToInt64();
    }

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

    public static int[] Bounds(IntPtr window) {
        Rect rect;
        if (!GetWindowRect(window, out rect)) return new int[0];
        return new int[] { rect.Left, rect.Top, rect.Right - rect.Left, rect.Bottom - rect.Top };
    }

    public static bool Print(IntPtr window, IntPtr device) {
        return PrintWindow(window, device, 2);
    }

    public static bool Activate(uint process, string titlePart) {
        var window = FindWindow(process, titlePart);
        return window != IntPtr.Zero && SetForegroundWindow(window);
    }
}
'@

$script:relayCode = @'
using System;
using System.Collections.Generic;
using System.Net;
using System.Net.Sockets;
using System.Threading;

public sealed class RigRelay : IDisposable {
    readonly TcpListener listener;
    readonly IPEndPoint target;
    readonly IPAddress[] sources;
    readonly List<Socket> sockets = new List<Socket>();
    int connections;
    bool stopped;

    public RigRelay(string targetAddress, int targetPort, string[] sourceAddresses) {
        target = new IPEndPoint(IPAddress.Parse(targetAddress), targetPort);
        sources = new IPAddress[sourceAddresses.Length];
        for (int i = 0; i < sourceAddresses.Length; i++) sources[i] = IPAddress.Parse(sourceAddresses[i]);
        listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        Thread acceptor = new Thread(Accept);
        acceptor.IsBackground = true;
        acceptor.Start();
    }

    public int Port { get { return ((IPEndPoint)listener.LocalEndpoint).Port; } }

    public int Connections { get { return Interlocked.CompareExchange(ref connections, 0, 0); } }

    void Accept() {
        for (;;) {
            Socket inner;
            try { inner = listener.AcceptSocket(); } catch (Exception) { return; }
            int index = Interlocked.Increment(ref connections) - 1;
            Socket outer = new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp);
            lock (sockets) {
                if (stopped) {
                    inner.Close();
                    outer.Close();
                    return;
                }
                sockets.Add(inner);
                sockets.Add(outer);
            }
            try {
                outer.Bind(new IPEndPoint(sources[index % sources.Length], 0));
                outer.Connect(target);
            } catch (Exception) {
                inner.Close();
                outer.Close();
                continue;
            }
            inner.NoDelay = true;
            outer.NoDelay = true;
            Pump(inner, outer);
            Pump(outer, inner);
        }
    }

    static void Pump(Socket from, Socket to) {
        Thread thread = new Thread(() => Copy(from, to));
        thread.IsBackground = true;
        thread.Start();
    }

    static void Copy(Socket from, Socket to) {
        byte[] buffer = new byte[65536];
        try {
            for (;;) {
                int read = from.Receive(buffer);
                if (read <= 0) break;
                int sent = 0;
                while (sent < read) sent += to.Send(buffer, sent, read - sent, SocketFlags.None);
            }
        } catch (Exception) {
        }
        try { to.Shutdown(SocketShutdown.Send); } catch (Exception) { }
    }

    public void Dispose() {
        listener.Stop();
        lock (sockets) {
            stopped = true;
            foreach (Socket socket in sockets) {
                try { socket.Close(); } catch (Exception) { }
            }
            sockets.Clear();
        }
    }
}
'@

function Start-RigRun {
    param([string]$Out)
    New-Item -ItemType Directory -Force $Out | Out-Null
    $script:logFile = Join-Path $Out 'rig.log'
    $script:detailFile = Join-Path $Out 'rig-detail.log'
    $script:failures = 0
    $script:passes = 0
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    if (-not ('RigWindows' -as [type])) { Add-Type -TypeDefinition $script:windowCode }
    if (-not ('RigRelay' -as [type])) { Add-Type -TypeDefinition $script:relayCode }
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

$script:root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$script:pageGuid = '478E4C81-075A-4232-808A-20D3DB2FA4D7'
$script:pageWindow = 'Preferences'

function Wait-RigUntil {
    param([scriptblock]$Condition, [double]$TimeoutSeconds = 10)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while ($watch.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        if (& $Condition) { return $true }
        Start-Sleep -Milliseconds 100
    }
    return $false
}

function Open-UnisonPage {
    param($Rig)
    [void](Invoke-Driver $Rig 'preferences' @($script:pageGuid))
    $id = [uint32]$Rig.Process.Id
    $window = $script:pageWindow
    return (Wait-RigUntil { [RigWindows]::FindControl($id, $window, 1001) -ne [IntPtr]::Zero })
}

function Close-UnisonPage {
    param($Rig)
    [void](Invoke-RigButton $Rig $script:pageWindow 'Cancel')
    $id = [uint32]$Rig.Process.Id
    $window = $script:pageWindow
    return (Wait-RigUntil { [RigWindows]::FindWindow($id, $window) -eq [IntPtr]::Zero } 5)
}

function Push-RigApply {
    param($Rig)
    $window = $script:pageWindow
    $pressed = Wait-RigUntil { Invoke-RigButton $Rig $window 'Apply' } 5
    Start-Sleep -Milliseconds 400
    return $pressed
}

function Get-PageText {
    param($Rig, [int]$Id)
    return [RigWindows]::ControlText([uint32]$Rig.Process.Id, $script:pageWindow, $Id)
}

function Set-PageText {
    param($Rig, [int]$Id, [string]$Text)
    return [RigWindows]::SetControlText([uint32]$Rig.Process.Id, $script:pageWindow, $Id, $Text)
}

function Set-PageTyped {
    param($Rig, [int]$Id, [string]$Text)
    return [RigWindows]::ReplaceControlText([uint32]$Rig.Process.Id, $script:pageWindow, $Id, $Text)
}

function Set-PageChoice {
    param($Rig, [int]$Id, [int]$Index)
    return [RigWindows]::SelectChoice([uint32]$Rig.Process.Id, $script:pageWindow, $Id, $Index)
}

function Get-PageChoice {
    param($Rig, [int]$Id)
    return [RigWindows]::SelectedChoice([uint32]$Rig.Process.Id, $script:pageWindow, $Id)
}

function Invoke-Client {
    param([string[]]$Arguments, [string]$Platform = 'x64')
    $exe = Join-Path $script:root "build\bin\$Platform\unison_client.exe"
    $output = @(& $exe @Arguments)
    return ,@($output | ForEach-Object { "$_" })
}

function Start-Client {
    param([string[]]$Arguments, [string]$OutFile, [string]$Platform = 'x64')
    $exe = Join-Path $script:root "build\bin\$Platform\unison_client.exe"
    return (Start-Process $exe -ArgumentList $Arguments -RedirectStandardOutput $OutFile -WindowStyle Hidden -PassThru)
}

function Get-PageChoiceCount {
    param($Rig, [int]$Id)
    return [RigWindows]::ChoiceCount([uint32]$Rig.Process.Id, $script:pageWindow, $Id)
}

function Push-PageButton {
    param($Rig, [int]$Id)
    return [RigWindows]::ClickControl([uint32]$Rig.Process.Id, $script:pageWindow, $Id)
}

function Get-WindowText {
    param($Rig, [string]$Title, [int]$Id)
    return [RigWindows]::ControlText([uint32]$Rig.Process.Id, $Title, $Id)
}

function Get-ListCount {
    param($Rig, [string]$Title, [int]$Id)
    return [RigWindows]::ListCount([uint32]$Rig.Process.Id, $Title, $Id)
}

function Select-ListItem {
    param($Rig, [string]$Title, [int]$Id, [int]$Index)
    return [RigWindows]::SelectListItem([uint32]$Rig.Process.Id, $Title, $Id, $Index)
}

function Push-WindowButton {
    param($Rig, [string]$Title, [int]$Id)
    return [RigWindows]::ClickControl([uint32]$Rig.Process.Id, $Title, $Id)
}

function Read-RigLines {
    param([string]$Path)
    if (-not (Test-Path $Path)) { return ,@() }
    $stream = New-Object IO.FileStream($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try {
        $reader = New-Object IO.StreamReader($stream)
        $text = $reader.ReadToEnd()
    } finally {
        $stream.Dispose()
    }
    return ,@($text -split "`r?`n" | Where-Object { $_ -ne '' })
}

function Get-ClientValue {
    param([string[]]$Lines, [string]$Name)
    foreach ($line in $Lines) {
        foreach ($part in ($line -split "`t")) {
            if ($part.StartsWith("$Name=")) { return $part.Substring($Name.Length + 1) }
        }
    }
    return $null
}

function Read-DumpPlaylists {
    param([string[]]$Lines)
    $lists = New-Object System.Collections.Generic.List[object]
    $current = $null
    foreach ($line in $Lines) {
        if ($line.StartsWith("P`t")) {
            $parts = $line -split "`t"
            $current = [pscustomobject]@{ Name = $parts[2]; Count = [int]$parts[3]; Extra = @($parts[4..($parts.Count - 1)]); Entries = New-Object System.Collections.Generic.List[string] }
            $lists.Add($current)
        } elseif ($line.StartsWith("E`t") -and $current) {
            $current.Entries.Add($line)
        }
    }
    return ,$lists.ToArray()
}

function Compare-DumpPlaylists {
    param($Expected, $Actual)
    if ($Expected.Count -ne $Actual.Count) { return "expected $($Expected.Count) playlists, found $($Actual.Count)" }
    for ($i = 0; $i -lt $Expected.Count; $i++) {
        if ($Expected[$i].Name -cne $Actual[$i].Name) { return "playlist $i is '$($Actual[$i].Name)', expected '$($Expected[$i].Name)'" }
        if ($Expected[$i].Entries.Count -ne $Actual[$i].Entries.Count) { return "'$($Expected[$i].Name)' has $($Actual[$i].Entries.Count) entries, expected $($Expected[$i].Entries.Count)" }
        if (($Expected[$i].Entries -join "`n") -cne ($Actual[$i].Entries -join "`n")) { return "'$($Expected[$i].Name)' differs in its entries" }
    }
    return ''
}

function Get-RigListItems {
    param($List)
    if ($List.PSObject.Properties['Entries']) { return ,@($List.Entries) }
    if ($List.PSObject.Properties['Paths']) { return ,@($List.Paths) }
    return ,@()
}

function Get-RigListKey {
    param($List)
    return $List.Name + "`n" + ((Get-RigListItems $List) -join "`n")
}

function Get-RigListText {
    param($List)
    return "'$($List.Name)' ($((Get-RigListItems $List).Count) entries)"
}

function Compare-RigLists {
    param($Expected, $Actual, [switch]$InOrder, [string[]]$MayBeGone = @())
    $wanted = @($Expected | Where-Object { $null -ne $_ })
    $found = @($Actual | Where-Object { $null -ne $_ })
    $left = New-Object 'System.Collections.Generic.Dictionary[string,int]' ([StringComparer]::Ordinal)
    foreach ($list in $found) {
        $key = Get-RigListKey $list
        if ($left.ContainsKey($key)) { $left[$key] = $left[$key] + 1 } else { $left[$key] = 1 }
    }
    $kept = New-Object System.Collections.Generic.List[string]
    $missing = New-Object System.Collections.Generic.List[string]
    foreach ($list in $wanted) {
        $key = Get-RigListKey $list
        if ($left.ContainsKey($key) -and $left[$key] -gt 0) {
            $left[$key] = $left[$key] - 1
            $kept.Add($key)
        } elseif ($MayBeGone -cnotcontains $list.Name) {
            $missing.Add((Get-RigListText $list))
        }
    }
    $extra = New-Object System.Collections.Generic.List[string]
    foreach ($list in $found) {
        $key = Get-RigListKey $list
        if ($left[$key] -gt 0) {
            $left[$key] = $left[$key] - 1
            $extra.Add((Get-RigListText $list))
        }
    }
    $problems = New-Object System.Collections.Generic.List[string]
    if ($missing.Count -gt 0) { $problems.Add("missing $($missing -join ', ')") }
    if ($extra.Count -gt 0) { $problems.Add("not expected $($extra -join ', ')") }
    if ($problems.Count -eq 0 -and $InOrder) {
        for ($i = 0; $i -lt $found.Count; $i++) {
            if ((Get-RigListKey $found[$i]) -cne $kept[$i]) {
                $problems.Add("in another order: place $($i + 1) holds $(Get-RigListText $found[$i]), expected '$(($kept[$i] -split "`n")[0])'")
                break
            }
        }
    }
    return ($problems -join '; ')
}

function Get-RigFollowerDifference {
    param($Shared, $Own, $Lists, [switch]$InOrder, [switch]$OwnMayBeAdopted)
    $mirrors = @($Lists | Where-Object { $null -ne $_ -and $_.Mirror })
    $others = @($Lists | Where-Object { $null -ne $_ -and -not $_.Mirror })
    $gone = if ($OwnMayBeAdopted) { [string[]]@($mirrors | ForEach-Object { $_.Name }) } else { [string[]]@() }
    $problems = New-Object System.Collections.Generic.List[string]
    $difference = Compare-RigLists $Shared $mirrors -InOrder:$InOrder
    if ($difference) { $problems.Add("mirrors: $difference") }
    $difference = Compare-RigLists $Own $others -MayBeGone $gone
    if ($difference) { $problems.Add("playlists of its own: $difference") }
    return ($problems -join '; ')
}

function Get-RigProfileState {
    param($Rig)
    $state = @{}
    Get-ChildItem $Rig.Profile -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notlike '*\unison-testdriver\*' -and $_.Name -ne 'running' } | ForEach-Object {
        $state[$_.FullName.Substring($Rig.Profile.Length + 1)] = "$($_.Length)|$($_.LastWriteTimeUtc.Ticks)"
    }
    return $state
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
        $script:passes++
        Write-Rig "  pass: $Text"
    } else {
        $script:failures++
        Write-Rig "  FAIL: $Text"
    }
}

function Complete-RigRun {
    param([string]$Out)
    $result = if ($script:failures -eq 0 -and $script:passes -gt 0) { 'PASS' } else { 'FAIL' }
    Write-Rig "finished: $result, $($script:failures) failed checks, $($script:passes) passed"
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

function Save-RigWindowShot {
    param($Rig, [string]$Title, [string]$Path)
    try {
        $window = [RigWindows]::FindWindow([uint32]$Rig.Process.Id, $Title)
        if ($window -eq [IntPtr]::Zero) { Write-Rig "no window '$Title' to picture"; return }
        $bounds = [RigWindows]::Bounds($window)
        if ($bounds.Count -ne 4 -or $bounds[2] -le 0 -or $bounds[3] -le 0) { return }
        $bitmap = New-Object System.Drawing.Bitmap $bounds[2], $bounds[3]
        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
        $device = $graphics.GetHdc()
        [void][RigWindows]::Print($window, $device)
        $graphics.ReleaseHdc($device)
        $bitmap.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
        $graphics.Dispose()
        $bitmap.Dispose()
    } catch {
        Write-Rig "window picture failed: $($_.Exception.Message)"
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
        if ($watch.Elapsed.TotalSeconds -gt $TimeoutSeconds) {
            Write-Rig "  $($Rig.Name) not ready after $TimeoutSeconds s"
            $Rig.Process.Refresh()
            Write-Rig "  $($Rig.Name) responding: $($Rig.Process.Responding)"
            foreach ($line in [RigWindows]::Describe([uint32]$Rig.Process.Id, $true)) { Write-Rig "  $($Rig.Name) window: $line" }
            return -1
        }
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
    $answer = $null
    for ($attempt = 0; $null -eq $answer; $attempt++) {
        try {
            $answer = [IO.File]::ReadAllText($result, [Text.Encoding]::UTF8)
        } catch {
            if ($attempt -ge 100) { throw }
            Start-Sleep -Milliseconds 20
        }
    }
    $lines = @($answer -split "`n" | Where-Object { $_ -ne '' })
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

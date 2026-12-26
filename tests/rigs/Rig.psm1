Set-StrictMode -Version 2

$script:logFile = $null
$script:detailFile = $null
$script:outFolder = $null
$script:failures = 0
$script:passes = 0
$script:sevenZip = 'C:\Program Files\7-Zip\7z.exe'
$script:discovery = 0
$script:installs = New-Object System.Collections.Generic.List[object]
$script:leaders = @{}
$script:peers = @()
$script:watch = $null

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$cache = Join-Path $root 'cache'
$bin = Join-Path $root 'build\bin'
$package = Join-Path $root 'build\package\foo_unison.fb2k-component'
$rigFolder = Join-Path $root 'rigs'

$builds = [ordered]@{
    '1.6.20' = @{ Installer = 'foobar2000_v1.6.20.exe'; Platform = 'Win32'; Old = $true }
    '2.26.3-x86' = @{ Installer = 'foobar2000_v2.26.3.exe'; Platform = 'Win32'; Old = $false }
    '2.26.3-x64' = @{ Installer = 'foobar2000-x64_v2.26.3.exe'; Platform = 'x64'; Old = $false }
}

$idAutosave = 1001
$idDelay = 1003
$idFallback = 1005
$idAutosaveStatus = 1006
$idRole = 1101
$idName = 1102
$idPort = 1103
$idKey = 1104
$idIgnore = 1105
$idStatus = 1106
$idMain = 1109
$idSearch = 1110
$idAddress = 1112
$idReturn = 1113
$idTags = 1114
$idSyncNow = 1115
$idDecisions = 1116
$idBackups = 1117
$idOptions = 1118
$idRestore = 1119
$idClashList = 1201
$idKeep = 1202
$idReplace = 1203
$idSkip = 1204
$idDeleteText = 1205
$idDeleteYes = 1206
$idDeleteNo = 1207
$idSkippedList = 1208
$idAgain = 1209
$idKeepAll = 1210
$idReplaceAll = 1211
$idSkipAll = 1212
$idDeleteList = 1214
$idOrder = 1301
$idRemoved = 1302
$idAdded = 1303
$idLeaderOrder = 1304
$idExact = 1305
$idResult = 1306
$idBackupList = 1401
$idRestoreResult = 1402

$roleOff = 0
$roleLeader = 1
$roleFollower = 2

$titlePage = 'Preferences'
$titleDecisions = 'Unison: decisions'
$titleOptions = 'Unison: mirror options'
$titleRestore = 'Unison: restore a backup'
$titlePanel = 'Unison Playlist Manager'
$titleBuiltinPanel = 'Playlist Manager'
$titleInstaller = 'foobar2000 Component Installer'
$titleComponents = 'Preferences: Components'
$titleBackups = 'unison-backups'

$pageGuid = '478E4C81-075A-4232-808A-20D3DB2FA4D7'
$panelClass = '{C604665B-6BA2-4176-8361-4833B1554E34}'
$mirrorProperty = '9B526E5C-C5B7-4FE6-B2E7-C4DDFC882998'
$leaderIdProperty = '647A018B-05AA-4232-A7B3-6BD03BBD55EB'
$verboseSetting = '7DF7D1C7-817A-48C9-A46E-56A21FCE0A0B'
$discoverySetting = 'C91161D2-9627-4C22-B675-E2EDC1B02D68'
$productPort = 47816

$ignored = @('selection', 'library viewer selection')
$defaultIgnore = "Selection`r`nLibrary Viewer Selection"
$menuRevert = 'Revert to leader'
$menuDetach = 'Detach from leader'

$sync = @{
    Synced = 'synced'
    Edited = 'edited'
    Held = 'held'
    Updating = 'updating'
    Offline = 'offline'
    Decision = 'decision'
    Shared = 'shared'
    NotShared = 'not shared'
}

$reason = @{
    Following = 'before following'
    TakingOver = 'before taking over playlists'
    Deleting = 'before deleting mirrors'
    Exact = 'before reverting'
}

$say = @{
    Connected = 'Connected to *'
    ConnectedTo = 'Connected to "{0}"*'
    Mirrored = 'Connected to *Playlists mirrored: {0}.*'
    ConnectedWaiting = 'Connected to *Waiting for your decision: {0}.*'
    Waiting = '*Waiting for your decision: {0}.*'
    WaitingAny = '*Waiting for your decision*'
    NotConnected = 'Not connected to *'
    KeyRefused = '*the leader asks for a network key*'
    KeyRefusedRetry = '*the leader asks for a network key*every 30 seconds*'
    FirstBackupFailed = '*backup of this PC*could not be saved*'
    BackupFailedAny = '*could not be saved*'
    Listening = 'Listening on *, port {0}.*'
    PortTaken = 'Not serving followers:*in use*'
    Followers = '*Followers connected: {0}*'
    FollowerNamed = '*Followers connected: 1 ({0})*'
    FollowersShared = '*Followers connected: {0}*Playlists shared: {1}.'
    FollowerCount = 'Followers connected: (\d+)'
    Off = 'Off.*'
    PressApply = 'Press Apply*'
    PickLeader = '*more than one was found. Pick one*'
    BadAddress = 'The address {0} is neither an IP address nor a name that can be looked up.*'
    SearchDone = '*The search *'
    SearchNone = '*The search found no leader on this network.*'
    SearchOne = '*The search found 1 leader.*'
    AutosaveNothing = 'Nothing saved yet since foobar2000 started.'
    AutosaveSaved = 'Last saved at *'
    ChoiceFound = '^(?<name>.*) at (?<address>[^ ]+)( \(key needed\))?$'
    AskKeep = 'Keep {0} playlists of yours as local copies? *'
    AskReplace = 'Replace {0} playlists of yours with the leader''s? *'
    AskSkip = 'Leave {0} playlists of the leader''s out on this PC? *'
    AskLeaderOrder = '{0} back to the leader''s order. *Go ahead?'
    AskExact = 'Every mirror with changes of yours goes back to exactly the leader''s playlist*Go ahead?'
    AskDeleteAny = 'The leader deleted *'
    AskDeleteMany = 'The leader deleted {0} playlists. *'
    AskDeleteManyWhole = 'The leader deleted {0} playlists. Delete them here too? *'
    AskDeleteOne = 'The leader deleted this playlist. Delete it here too? *"{0}"'
    BackInOrder = '*back to the leader''s order*'
    BackToExact = '*saved to a backup and then go* back to the leader''s playlist*'
    TooltipRemoved = '*{0} removed here*'
    TooltipOffline = '*not connected to the leader*{0} removed here*'
    WhyEdited = '*Sync: edited; Mirror of *: {0} removed here*'
    WhySynced = '*Sync: synced; Mirror of *: the same as the leader''s playlist*'
    WhyLocked = '*Sync: held; Mirror of *: locked by another component*'
    WhyOffline = '*Sync: offline; Mirror of *: not connected to the leader*'
    WhyDecision = '*Sync: decision; *'
    WhyShared = '*Sync: shared; Followers mirror this playlist*'
    LogConnected = '*connected to the leader "*'
    LogConnectedTo = 'connected to the leader "(?<name>.*)" at (?<address>\S+)\s*$'
    LogFollower = '*follower "{0}" connected from*'
    LogList = '*playlist list * playlists arrived*'
    LogLocked = '*"{0}" is locked by another component*'
    LogBackupSkipped = '*a backup was not saved: the follower that asked for it had stopped before it could start*'
    LogKeyMissing = '*refused *: it does not have the network key*'
    LogTags = '*reading tags of {0} new tracks, {1} more waiting*'
    LogAutosaved = '*saved configuration and playlists after a change*'
    LogStep = 'a step took (?<ms>\d+) ms'
    LogRevertOne = '*reverting "{0}" to the leader''s playlist, after a backup*'
    LogRevertTwo = '*reverting "{0}", "{1}" to the leader''s playlists, after a backup*'
    LogRevertAny = '*revert*'
    LogGoneWhileAway = '*deleted here while this PC was not following*listed under Decisions*'
    LogSynced = '*Unison: synced: *'
    LogDeleted = '\d+ deleted'
    LogKeptCopy = '*kept your changes*'
    LogSavedBackup = '*saved a backup*'
    LogDecision = '*decision*'
    LogDetached = '*"{0}" is detached from the leader*'
    LogNewIdentity = '*this one takes a new identity*'
    Comparing = '*What differs: not compared yet*'
    AnswersWait = '*{0} carried out once the leader is connected*'
    Differs = '*What differs: {0} only here, {1} only on the leader*'
    DiffersOrder = '*What differs: the same tracks in another order*'
    Restored = '{0} added at the end of the list.*'
    RestoredPart = '{0} added at the end of the list. Not everything came back: *{1}*'
    RestoreLeader = '*so its followers get these playlists too*'
    LogRefused = '*did not allow*'
}

$failureLines = @(
    'a step failed and was skipped',
    'could not be updated here',
    'could not be checked',
    'could not save a backup',
    'a playlist could not be read for a follower',
    'could not be given an id',
    'foobar2000 did not allow',
    'did not save its configuration',
    'was left behind',
    'cannot serve followers',
    'could not be saved, so',
    'could not be read, so',
    'could not be started',
    'could not finish that',
    'could not take that drop',
    'saving failed',
    'failed; it is tried again',
    'keep disappearing',
    'not everything came back'
)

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

    public static string ChoiceText(uint process, string titlePart, int id, int index) {
        var control = FindControl(process, titlePart, id);
        if (control == IntPtr.Zero) return null;
        var text = new StringBuilder(1024);
        SendMessage(control, 0x0148, new IntPtr(index), text);
        return text.ToString();
    }

    public static string ListText(uint process, string titlePart, int id, int index) {
        var control = FindControl(process, titlePart, id);
        if (control == IntPtr.Zero) return null;
        var text = new StringBuilder(4096);
        SendMessage(control, 0x0189, new IntPtr(index), text);
        return text.ToString();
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

    public static bool PostClick(uint process, string titlePart, int id) {
        var control = FindControl(process, titlePart, id);
        if (control == IntPtr.Zero || !IsWindowEnabled(control)) return false;
        return PostMessage(control, 0x00F5, IntPtr.Zero, IntPtr.Zero);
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

$script:screenCode = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public static class RigScreen {
    delegate bool EnumProc(IntPtr window, IntPtr parameter);
    [StructLayout(LayoutKind.Sequential)] struct Rect { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] struct Point { public int X, Y; }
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
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessage(IntPtr window, uint message, IntPtr w, StringBuilder l);
    [DllImport("user32.dll")] static extern int GetMenuItemCount(IntPtr menu);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetMenuString(IntPtr menu, uint item, StringBuilder text, int capacity, uint flags);
    [DllImport("user32.dll")] static extern uint GetMenuState(IntPtr menu, uint item, uint flags);
    [DllImport("user32.dll")] static extern bool GetMenuItemRect(IntPtr window, IntPtr menu, uint item, out Rect rect);
    [DllImport("user32.dll")] static extern bool MoveWindow(IntPtr window, int x, int y, int width, int height, bool repaint);
    [DllImport("oleacc.dll")] static extern int AccessibleObjectFromWindow(IntPtr window, uint id, ref Guid iid, [MarshalAs(UnmanagedType.IUnknown)] out object result);
    [StructLayout(LayoutKind.Sequential)] struct Input { public int Size; public int Flags; public IntPtr Active; public IntPtr Focus; public IntPtr Capture; public IntPtr MenuOwner; public IntPtr MoveSize; public IntPtr Caret; public Rect CaretPlace; }
    [DllImport("user32.dll")] static extern bool GetGUIThreadInfo(uint thread, ref Input input);
    [DllImport("user32.dll")] static extern int GetDlgCtrlID(IntPtr window);

    static string ClassOf(IntPtr window) { var text = new StringBuilder(256); GetClassName(window, text, text.Capacity); return text.ToString(); }
    static uint OwnerOf(IntPtr window) { uint owner; GetWindowThreadProcessId(window, out owner); return owner; }

    public static string Title(IntPtr window) { var text = new StringBuilder(512); GetWindowText(window, text, text.Capacity); return text.ToString(); }

    public static IntPtr MainWindow(uint process) {
        IntPtr result = IntPtr.Zero;
        EnumWindows((window, p) => {
            if (OwnerOf(window) == process && IsWindowVisible(window) && ClassOf(window) == "{97E27FAA-C0B3-4b8e-A693-ED7881E99FC1}") { result = window; return false; }
            return true;
        }, IntPtr.Zero);
        return result;
    }

    public static List<IntPtr> Descendants(IntPtr parent) {
        var found = new List<IntPtr>();
        EnumChildWindows(parent, (child, p) => { if (IsWindowVisible(child)) found.Add(child); return true; }, IntPtr.Zero);
        return found;
    }

    public static List<IntPtr> ChildrenOf(IntPtr parent, string className) {
        return Descendants(parent).FindAll(child => ClassOf(child) == className);
    }

    public static IntPtr Child(IntPtr parent, string className) {
        var found = ChildrenOf(parent, className);
        return found.Count > 0 ? found[0] : IntPtr.Zero;
    }

    public static string Describe(IntPtr window) {
        Rect rect;
        GetWindowRect(window, out rect);
        return string.Format("{0:X} class={1} text=[{2}] rect={3},{4},{5},{6} accchildren={7}", window.ToInt64(), ClassOf(window), Title(window), rect.Left, rect.Top, rect.Right, rect.Bottom, ChildCount(window));
    }

    public static int[] Bounds(IntPtr window) {
        Rect rect;
        if (!GetWindowRect(window, out rect)) return new int[0];
        return new int[] { rect.Left, rect.Top, rect.Right, rect.Bottom };
    }

    public static void Place(IntPtr window, int x, int y, int width, int height) { ShowWindow(window, 9); MoveWindow(window, x, y, width, height, true); }

    public static string Foreground() { IntPtr window = GetForegroundWindow(); return string.Format("{0} [{1}] pid {2}", ClassOf(window), Title(window), OwnerOf(window)); }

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

    public static int FocusedControl(IntPtr window) {
        uint ignored;
        var input = new Input();
        input.Size = Marshal.SizeOf(typeof(Input));
        return GetGUIThreadInfo(GetWindowThreadProcessId(window, out ignored), ref input) && input.Focus != IntPtr.Zero ? GetDlgCtrlID(input.Focus) : 0;
    }

    public static bool PointIn(IntPtr window, int x, int y) {
        IntPtr found = WindowFromPoint(new Point { X = x, Y = y });
        return found != IntPtr.Zero && GetAncestor(found, 2) == window;
    }

    public static void MoveTo(int x, int y) {
        SetCursorPos(x, y);
        mouse_event(0x0001, 0, 0, 0, UIntPtr.Zero);
    }

    static void Press(int x, int y, bool right) {
        MoveTo(x, y);
        Thread.Sleep(150);
        mouse_event(right ? 0x0008u : 0x0002u, 0, 0, 0, UIntPtr.Zero);
        Thread.Sleep(80);
        mouse_event(right ? 0x0010u : 0x0004u, 0, 0, 0, UIntPtr.Zero);
    }

    public static string Refusal(IntPtr window, int x, int y) {
        if (GetForegroundWindow() != window) return "the window is not in front: " + Foreground();
        if (!PointIn(window, x, y)) {
            MoveTo(3, 3);
            Thread.Sleep(500);
        }
        if (!PointIn(window, x, y)) return "the point " + x + "," + y + " is not over the window but over " + Describe(WindowFromPoint(new Point { X = x, Y = y }));
        return "";
    }

    public static string Click(IntPtr window, int x, int y) {
        string refusal = Refusal(window, x, y);
        if (refusal.Length == 0) Press(x, y, false);
        return refusal;
    }

    public static string DoubleClick(IntPtr window, int x, int y) {
        string refusal = Refusal(window, x, y);
        if (refusal.Length > 0) return refusal;
        Press(x, y, false);
        Thread.Sleep(60);
        mouse_event(0x0002u, 0, 0, 0, UIntPtr.Zero);
        Thread.Sleep(40);
        mouse_event(0x0004u, 0, 0, 0, UIntPtr.Zero);
        return "";
    }

    public static string RightClick(IntPtr window, int x, int y) {
        string refusal = Refusal(window, x, y);
        if (refusal.Length == 0) Press(x, y, true);
        return refusal;
    }

    public static string CtrlClick(IntPtr window, int x, int y) {
        string refusal = Refusal(window, x, y);
        if (refusal.Length > 0) return refusal;
        keybd_event(0x11, 0, 0, UIntPtr.Zero);
        Thread.Sleep(60);
        Press(x, y, false);
        Thread.Sleep(60);
        keybd_event(0x11, 0, 2, UIntPtr.Zero);
        return "";
    }

    public static string Drag(IntPtr window, int x1, int y1, int x2, int y2) {
        string refusal = Refusal(window, x1, y1);
        if (refusal.Length == 0) refusal = Refusal(window, x2, y2);
        if (refusal.Length > 0) return refusal;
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

    internal static Accessibility.IAccessible Accessible(IntPtr window) {
        Guid iid = new Guid("618736E0-3C3D-11CF-810C-00AA00389B71");
        object found;
        if (AccessibleObjectFromWindow(window, 0xFFFFFFFC, ref iid, out found) != 0 || found == null) return null;
        return found as Accessibility.IAccessible;
    }

    public static int ChildCount(IntPtr window) {
        try { var accessible = Accessible(window); return accessible == null ? -1 : accessible.accChildCount; } catch { return -2; }
    }

    public static bool HasRows(IntPtr window) { string name = ClassOf(window); return name == "SysListView32" || name == "libPPUI:CListControl"; }

    public static int RowCount(IntPtr list) { return (int)SendMessage(list, 0x1004, IntPtr.Zero, IntPtr.Zero); }

    public static int[] Pixels(int left, int top, int width, int height) {
        var found = new int[width * height];
        using (var bitmap = new System.Drawing.Bitmap(width, height))
        using (var graphics = System.Drawing.Graphics.FromImage(bitmap)) {
            graphics.CopyFromScreen(left, top, 0, 0, bitmap.Size);
            for (int y = 0; y < height; y++) for (int x = 0; x < width; x++) found[y * width + x] = bitmap.GetPixel(x, y).ToArgb();
        }
        return found;
    }

    public static int Different(int[] one, int[] two) {
        if (one.Length != two.Length) return -1;
        int count = 0;
        for (int i = 0; i < one.Length; i++) if (one[i] != two[i]) count++;
        return count;
    }

    public static int TopRow(IntPtr list) {
        if (ClassOf(list) == "SysListView32") return (int)SendMessage(list, 0x1027, IntPtr.Zero, IntPtr.Zero);
        Rect rect;
        GetWindowRect(list, out rect);
        var accessible = Accessible(list);
        int count = RowCount(list);
        for (int i = 1; accessible != null && i <= count; ++i) {
            int left, top, width, height;
            try { accessible.accLocation(out left, out top, out width, out height, i); } catch { continue; }
            if (height > 0 && top >= rect.Top) return i - 1;
        }
        return -1;
    }

    public static void ShowRow(IntPtr list, int index) { SendMessage(list, 0x1013, new IntPtr(index), IntPtr.Zero); }

    public static string Question(uint process) {
        string text = "";
        EnumWindows((window, p) => {
            if (OwnerOf(window) != process || !IsWindowVisible(window) || ClassOf(window) != "#32770") return true;
            var parts = Descendants(window);
            if (!parts.Exists(part => Title(part).Replace("&", "") == "Yes")) return true;
            text = "(a question whose text cannot be read)";
            foreach (IntPtr part in parts) if (ClassOf(part) == "Static" && Title(part).Length > 0) text = Title(part);
            return false;
        }, IntPtr.Zero);
        return text;
    }

    public static bool SelectRow(IntPtr list, int index, bool more) {
        if (index < 0 || index >= RowCount(list)) return false;
        try {
            var accessible = Accessible(list);
            if (accessible == null) return false;
            accessible.accSelect(more ? 8 : 3, index + 1);
            return true;
        } catch { return false; }
    }

    public static List<string> Rows(IntPtr list) {
        var rows = new List<string>();
        Accessibility.IAccessible accessible;
        int count = 0;
        try {
            accessible = Accessible(list);
            if (accessible == null) return rows;
            count = accessible.accChildCount;
        } catch { return rows; }
        for (int i = 1; i <= count; ++i) {
            try { if (Convert.ToInt32(accessible.get_accRole(i)) != 0x22) continue; } catch { continue; }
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

    public static List<string> Tooltips(uint process) {
        var texts = new List<string>();
        EnumWindows((window, p) => {
            if (OwnerOf(window) != process || !IsWindowVisible(window) || !ClassOf(window).StartsWith("tooltips_class32", StringComparison.Ordinal)) return true;
            var text = new StringBuilder(1024);
            SendMessage(window, 0x000D, (IntPtr)text.Capacity, text);
            texts.Add(text.ToString());
            return true;
        }, IntPtr.Zero);
        return texts;
    }

    public static int HeaderCount(IntPtr header) {
        return (int)SendMessage(header, 0x1200, IntPtr.Zero, IntPtr.Zero);
    }

    static List<KeyValuePair<IntPtr, IntPtr>> MenuWindows() {
        var found = new List<KeyValuePair<IntPtr, IntPtr>>();
        EnumWindows((window, p) => {
            if (IsWindowVisible(window) && ClassOf(window) == "#32768") found.Add(new KeyValuePair<IntPtr, IntPtr>(window, SendMessage(window, 0x01E1, IntPtr.Zero, IntPtr.Zero)));
            return true;
        }, IntPtr.Zero);
        return found;
    }

    static string ItemText(IntPtr menu, int item) {
        var text = new StringBuilder(256);
        GetMenuString(menu, (uint)item, text, text.Capacity, 0x400);
        return text.ToString();
    }

    public static List<string> Menus() {
        var lines = new List<string>();
        int level = 0;
        foreach (var pair in MenuWindows()) {
            IntPtr menu = pair.Value;
            if (menu == IntPtr.Zero) { lines.Add("menu window without a menu handle"); continue; }
            level++;
            lines.Add("menu " + level);
            int count = GetMenuItemCount(menu);
            for (int i = 0; i < count; i++) {
                uint state = GetMenuState(menu, (uint)i, 0x400);
                var flags = new List<string>();
                if ((state & 0x800) != 0) flags.Add("separator");
                if ((state & 0x1) != 0) flags.Add("grayed");
                if ((state & 0x2) != 0) flags.Add("disabled");
                if ((state & 0x8) != 0) flags.Add("checked");
                if ((state & 0x10) != 0) flags.Add("submenu");
                if ((state & 0x80) != 0) flags.Add("hilite");
                lines.Add(string.Format("{0}: [{1}] {2}", i, ItemText(menu, i).Replace("&", "").Replace("\t", " <tab> "), string.Join(",", flags)));
            }
        }
        return lines;
    }

    public static bool ClickMenuItem(string wanted) {
        foreach (var pair in MenuWindows()) {
            IntPtr menu = pair.Value;
            if (menu == IntPtr.Zero) continue;
            int count = GetMenuItemCount(menu);
            for (int i = 0; i < count; i++) {
                if (ItemText(menu, i).Split('\t')[0].Replace("&", "") != wanted) continue;
                Rect rect;
                if (!GetMenuItemRect(IntPtr.Zero, menu, (uint)i, out rect)) continue;
                Press((rect.Left + rect.Right) / 2, (rect.Top + rect.Bottom) / 2, false);
                return true;
            }
        }
        return false;
    }
}

public sealed class RigRowWatch {
    readonly IntPtr list;
    readonly int row;
    readonly Thread thread;
    readonly List<string> seen = new List<string>();
    volatile bool stopping;
    int looks;

    public RigRowWatch(IntPtr window, int index) {
        list = window;
        row = index + 1;
        thread = new Thread(Run);
        thread.IsBackground = true;
        thread.Start();
    }

    public int Looks { get { return looks; } }

    public string[] Stop() {
        stopping = true;
        thread.Join(5000);
        lock (seen) return seen.ToArray();
    }

    void Run() {
        Accessibility.IAccessible accessible = null;
        while (!stopping) {
            try {
                if (accessible == null) accessible = RigScreen.Accessible(list);
                string text = accessible.get_accDescription(row) ?? "";
                lock (seen) if (seen.Count == 0 || seen[seen.Count - 1] != text) seen.Add(text);
                looks++;
            } catch { accessible = null; }
            Thread.Sleep(20);
        }
    }
}
'@

$script:dataCode = @'
using System;
using System.Collections.Generic;
using System.Net;
using System.Net.NetworkInformation;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public sealed class RigList {
    public int Index { get; set; }
    public string Name { get; set; }
    public int Count { get; set; }
    public string Flags { get; set; }
    public string[] Extra { get; set; }
    public bool Mirror { get; set; }
    public string Tag { get; set; }
    public string LeaderId { get; set; }
    public List<string> Entries { get; set; }
    public List<string> Paths { get; set; }
}

public static class RigDump {
    public static string Plain(string text) {
        if (text.IndexOf('\\') < 0) return text;
        var plain = new StringBuilder(text.Length);
        for (int i = 0; i < text.Length; i++) {
            if (text[i] != '\\' || i + 1 == text.Length) { plain.Append(text[i]); continue; }
            char next = text[++i];
            plain.Append(next == 't' ? '\t' : next == 'n' ? '\n' : next == 'r' ? '\r' : next);
        }
        return plain.ToString();
    }

    public static string PathOf(string line) {
        int first = line.IndexOf('\t');
        int second = line.IndexOf('\t', first + 1);
        return Plain(line.Substring(second + 1));
    }

    public static RigList[] Read(string[] lines, string mirror, string leader) {
        var lists = new List<RigList>();
        RigList current = null;
        foreach (string line in lines) {
            if (line.StartsWith("P\t", StringComparison.Ordinal)) {
                string[] parts = line.Split('\t');
                current = new RigList { Index = int.Parse(parts[1]), Name = Plain(parts[2]), Count = int.Parse(parts[3]), Flags = parts.Length > 4 ? parts[4] : "", Tag = "", LeaderId = "", Entries = new List<string>(), Paths = new List<string>() };
                current.Extra = new string[Math.Max(0, parts.Length - 4)];
                Array.Copy(parts, parts.Length - current.Extra.Length, current.Extra, 0, current.Extra.Length);
                lists.Add(current);
            } else if (current != null && line.StartsWith("X\t", StringComparison.Ordinal)) {
                string[] parts = line.Split('\t');
                if (string.Equals(parts[1], mirror, StringComparison.OrdinalIgnoreCase)) { current.Mirror = true; current.Tag = parts[2]; }
                if (string.Equals(parts[1], leader, StringComparison.OrdinalIgnoreCase)) current.LeaderId = parts[2];
            } else if (current != null && line.StartsWith("E\t", StringComparison.Ordinal)) {
                current.Entries.Add(line);
                current.Paths.Add(PathOf(line));
            }
        }
        return lists.ToArray();
    }
}

public static class RigSound {
    public static void Write(string path, double seconds, int tone) {
        const int rate = 8000;
        int size = (int)(rate * seconds);
        using (var writer = new System.IO.BinaryWriter(System.IO.File.Create(path))) {
            writer.Write(Encoding.ASCII.GetBytes("RIFF"));
            writer.Write(36 + size);
            writer.Write(Encoding.ASCII.GetBytes("WAVEfmt "));
            writer.Write(16);
            writer.Write((short)1);
            writer.Write((short)1);
            writer.Write(rate);
            writer.Write(rate);
            writer.Write((short)1);
            writer.Write((short)8);
            writer.Write(Encoding.ASCII.GetBytes("data"));
            writer.Write(size);
            var data = new byte[size];
            for (int i = 0; i < size; i++) data[i] = (byte)(128 + Math.Round(20 * Math.Sin(2 * Math.PI * tone * i / rate)));
            writer.Write(data);
        }
    }
}

public sealed class RigWatch {
    [DllImport("iphlpapi.dll")] static extern uint GetExtendedTcpTable(IntPtr table, ref int size, bool order, int family, int kind, uint reserved);
    [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(uint access, bool inherit, uint id);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern bool QueryFullProcessImageName(IntPtr process, uint flags, StringBuilder name, ref int size);

    readonly List<string> places;
    readonly HashSet<string> here = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
    readonly SortedSet<string> near = new SortedSet<string>(StringComparer.Ordinal);
    readonly SortedSet<string> far = new SortedSet<string>(StringComparer.Ordinal);
    readonly Thread thread;
    volatile bool stopping;
    int rounds;
    string trouble = "";

    public RigWatch(string[] watched) {
        places = new List<string>(watched);
        foreach (NetworkInterface card in NetworkInterface.GetAllNetworkInterfaces()) {
            foreach (UnicastIPAddressInformation address in card.GetIPProperties().UnicastAddresses) here.Add(address.Address.ToString());
        }
        here.Add("localhost");
        here.Add(Environment.MachineName);
        thread = new Thread(Run);
        thread.IsBackground = true;
        thread.Start();
    }

    public void Add(string place) { lock (places) places.Add(place); }

    public bool IsHere(string host) { return host.StartsWith("127.", StringComparison.Ordinal) || here.Contains(host); }

    public void Stop() { stopping = true; thread.Join(5000); }

    public int Rounds { get { return rounds; } }
    public string Trouble { get { return trouble; } }
    public string[] Near { get { lock (near) { var list = new string[near.Count]; near.CopyTo(list); return list; } } }
    public string[] Far { get { lock (near) { var list = new string[far.Count]; far.CopyTo(list); return list; } } }

    void Run() {
        var known = new Dictionary<uint, string>();
        var age = Environment.TickCount;
        while (!stopping) {
            if (unchecked(Environment.TickCount - age) > 3000) { known.Clear(); age = Environment.TickCount; }
            try { Look(known); rounds++; } catch (Exception error) { trouble = error.Message; }
            Thread.Sleep(100);
        }
    }

    string Watched(uint process) {
        IntPtr handle = OpenProcess(0x1000, false, process);
        if (handle == IntPtr.Zero) return "";
        try {
            var name = new StringBuilder(1024);
            int size = name.Capacity;
            if (!QueryFullProcessImageName(handle, 0, name, ref size)) return "";
            string path = name.ToString();
            lock (places) if (!places.Exists(place => path.StartsWith(place, StringComparison.OrdinalIgnoreCase))) return "";
            return System.IO.Path.GetFileName(System.IO.Path.GetDirectoryName(path));
        } finally {
            CloseHandle(handle);
        }
    }

    static int PortOf(int raw) { return ((raw & 0xFF) << 8) | ((raw >> 8) & 0xFF); }

    void Look(Dictionary<uint, string> known) {
        int size = 0;
        GetExtendedTcpTable(IntPtr.Zero, ref size, false, 2, 5, 0);
        size += 4096;
        IntPtr table = Marshal.AllocHGlobal(size);
        try {
            if (GetExtendedTcpTable(table, ref size, false, 2, 5, 0) != 0) return;
            int count = Marshal.ReadInt32(table);
            for (int i = 0; i < count; i++) {
                IntPtr row = new IntPtr(table.ToInt64() + 4 + i * 24);
                uint remote = unchecked((uint)Marshal.ReadInt32(row, 12));
                uint process = unchecked((uint)Marshal.ReadInt32(row, 20));
                if (remote == 0 || process == 0) continue;
                string owner;
                if (!known.TryGetValue(process, out owner)) { owner = Watched(process); known[process] = owner; }
                if (owner.Length == 0) continue;
                int port = PortOf(Marshal.ReadInt32(row, 16));
                int own = PortOf(Marshal.ReadInt32(row, 8));
                string host = new IPAddress(remote).ToString();
                lock (near) { if (IsHere(host)) near.Add(host + ":" + port); else far.Add(owner + "\t" + host + "\t" + port + "\t" + own); }
            }
        } finally {
            Marshal.FreeHGlobal(table);
        }
    }
}
'@

function Get-RigPort {
    param([string]$Name)
    $sum = 0
    foreach ($letter in $Name.ToLowerInvariant().ToCharArray()) { $sum = ($sum * 31 + [int]$letter) % 997 }
    return 42000 + $sum
}

function Start-RigRun {
    param([string]$Out, [string]$PortName = '', [string[]]$Peers = @())
    New-Item -ItemType Directory -Force $Out | Out-Null
    $script:outFolder = $Out
    $script:logFile = Join-Path $Out 'rig.log'
    $script:detailFile = Join-Path $Out 'rig-detail.log'
    $script:failures = 0
    $script:passes = 0
    $script:installs.Clear()
    $script:leaders = @{}
    $script:peers = @($Peers)
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    if (-not ('RigWindows' -as [type])) { Add-Type -TypeDefinition $script:windowCode }
    if (-not ('RigScreen' -as [type])) { Add-Type -TypeDefinition $script:screenCode -ReferencedAssemblies 'Accessibility', 'System.Drawing' }
    if (-not ('RigRelay' -as [type])) { Add-Type -TypeDefinition $script:relayCode }
    if (-not ('RigWatch' -as [type])) { Add-Type -TypeDefinition $script:dataCode }
    if (-not $PortName) { $PortName = [IO.Path]::GetFileNameWithoutExtension($MyInvocation.ScriptName) }
    $script:discovery = Get-RigPort $PortName
    $script:watch = New-Object RigWatch (,[string[]]@("$rigFolder\"))
    Write-Rig "every foobar2000 of this run searches and answers on UDP port $($script:discovery)"
}

function Get-RigDiscoveryPort { return $script:discovery }

function Write-Rig {
    param([string]$Text)
    $line = '{0} {1}' -f (Get-Date -Format 'HH:mm:ss.fff'), $Text
    [IO.File]::AppendAllText($script:logFile, $line + "`r`n", (New-Object Text.UTF8Encoding $false))
}

function Note {
    param([string]$Text)
    Write-Rig "note: $Text"
}

function Write-RigDetail {
    param([string]$Text)
    $line = '{0} {1}' -f (Get-Date -Format 'HH:mm:ss.fff'), $Text
    [IO.File]::AppendAllText($script:detailFile, $line + "`r`n", (New-Object Text.UTF8Encoding $false))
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

function Show-Difference {
    param([string]$Difference)
    if ($Difference) { return " - $Difference" }
    return ''
}

function Wait-RigUntil {
    param([scriptblock]$Condition, [double]$TimeoutSeconds = 10)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while ($watch.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        if (& $Condition) { return $true }
        Start-Sleep -Milliseconds 100
    }
    return $false
}

function Read-RigConsole {
    param($Rig)
    $lines = Read-RigLines (Join-Path $Rig.Driver 'console.log')
    return ,@($lines | Where-Object { $_.StartsWith("L`t") } | ForEach-Object { $_.Substring(2) })
}

function Get-FailureLines {
    param([string[]]$Lines)
    return ,@($Lines | Where-Object { $line = $_; @($failureLines | Where-Object { $line.IndexOf($_, [StringComparison]::OrdinalIgnoreCase) -ge 0 }).Count -gt 0 })
}

function Add-ExpectedLine {
    param($Rig, [string]$Text)
    if (@($failureLines | Where-Object { $_ -eq $Text }).Count -ne 1) { throw "'$Text' is not one of the lines that mean a failure" }
    $Rig.ExpectedLines = @(@($Rig.ExpectedLines) + @($Text))
}

function Test-RigConsoles {
    foreach ($rig in $script:installs) {
        if (-not $rig.Started) { continue }
        if (-not $rig.CrashesChecked) { Assert-NoCrash $rig }
        $bad = Get-FailureLines (Read-RigConsole $rig)
        foreach ($text in @($rig.ExpectedLines)) {
            $seen = @($bad | Where-Object { $_.IndexOf($text, [StringComparison]::OrdinalIgnoreCase) -ge 0 })
            Assert-Rig ($seen.Count -gt 0) "$($rig.Name): its console has the line this run caused on purpose, '$text' ($($seen.Count))"
            $bad = @($bad | Where-Object { $_.IndexOf($text, [StringComparison]::OrdinalIgnoreCase) -lt 0 })
        }
        foreach ($line in $bad) { Note "$($rig.Name) console: $line" }
        Assert-Rig ($bad.Count -eq 0) "$($rig.Name): none of the lines that mean a failure in its console from its first start to its end ($($bad.Count))"
    }
}

function Test-RigHost {
    param([string]$Address)
    $name = $Address -replace ':\d+$', ''
    return ($script:watch.IsHere($name) -or $script:peers -contains $name)
}

function Test-RigPeers {
    $script:watch.Stop()
    $strangers = New-Object System.Collections.Generic.List[string]
    $connects = 0
    foreach ($rig in $script:installs) {
        if (-not $rig.Started) { continue }
        foreach ($line in (Read-RigConsole $rig)) {
            if ($line -notlike $say.LogConnected) { continue }
            $connects++
            if ($line -notmatch $say.LogConnectedTo) { $strangers.Add("$($rig.Name) in a line that names no address: $line"); continue }
            if (-not (Test-RigHost $Matches['address'])) { $strangers.Add("$($rig.Name) to $($Matches['address'])") }
        }
    }
    foreach ($seen in $script:watch.Far) {
        $install, $name, $remotePort, $ownPort = $seen -split "`t"
        if ($script:peers -contains $name) { continue }
        if ($remotePort -eq $productPort) {
            $strangers.Add("$install to a leader on $name, port $remotePort")
        } elseif ($ownPort -eq $productPort -or $script:leaders.ContainsKey([int]$ownPort)) {
            $strangers.Add("$install from $name, on the port $ownPort it leads on")
        } else {
            Note "$install spoke to ${name}:$remotePort by itself, which is neither a leader's port nor came to one of this run's leaders"
        }
    }
    $watched = $script:watch.Rounds -gt 0 -and ($connects -eq 0 -or $script:watch.Near.Count + $script:watch.Far.Count -gt 0)
    if ($script:watch.Trouble) { Note "the watch over the connections had trouble: $($script:watch.Trouble)" }
    Assert-Rig ($strangers.Count -eq 0 -and $watched) "no foobar2000 of this run was ever connected to another PC$(if ($script:peers.Count) { " but $($script:peers -join ', ')" }) ($connects connects in the consoles, $($script:watch.Near.Count) addresses on this machine seen in $($script:watch.Rounds) looks)$(Show-Difference ($strangers -join '; '))"
}

function Complete-RigRun {
    param([string]$Out)
    foreach ($rig in $script:installs) { try { if ($rig.Installed) { if ($rig.Process -and -not $rig.Process.HasExited) { [void](Stop-Rig $rig) } } else { Stop-RigHard $rig } } catch { Assert-Rig $false "$($rig.Name) could not be ended: $($_.Exception.Message)" } }
    try { Test-RigConsoles } catch { Assert-Rig $false "the consoles could not be checked: $($_.Exception.Message)" }
    try { Test-RigPeers } catch { Assert-Rig $false "the connections could not be checked: $($_.Exception.Message)" }
    $result = if ($script:failures -eq 0 -and $script:passes -gt 0) { 'PASS' } else { 'FAIL' }
    Write-Rig "finished: $result, $($script:failures) failed checks, $($script:passes) passed"
    $part = Join-Path $Out 'DONE.part'
    [IO.File]::WriteAllText($part, $result)
    [IO.File]::Move($part, (Join-Path $Out 'DONE'))
}

function Stop-Leftovers {
    Get-Process foobar2000 -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith("$rigFolder\", [StringComparison]::OrdinalIgnoreCase) } | Stop-Process -Force
}

function New-RigObject {
    param([string]$Name, [string]$Folder, [string]$ProfileFolder, [string]$Platform)
    $rig = [pscustomobject]@{
        Name = $Name
        Dir = $Folder
        Exe = Join-Path $Folder 'foobar2000.exe'
        Profile = $ProfileFolder
        Driver = Join-Path $ProfileFolder 'unison-testdriver'
        Platform = $Platform
        Process = $null
        Counter = 0
        Started = $false
        Installed = $false
        Discovery = $script:discovery
        Ported = $false
        Own = @()
        Adopting = $false
        ExpectedLines = @()
        CrashesChecked = $false
    }
    $script:installs.Add($rig)
    return $rig
}

function New-Rig {
    param([string]$Name, [string]$Build)
    if (-not $builds.Contains($Build)) { throw "no foobar2000 build called $Build" }
    $dir = Join-Path $rigFolder $Name
    if (Test-Path $dir) { Remove-Item $dir -Recurse -Force }
    $installer = Join-Path $cache $builds[$Build].Installer
    & $script:sevenZip x $installer "-o$dir" -y | Out-Null
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path (Join-Path $dir 'foobar2000.exe'))) { throw "could not unpack $installer into $dir" }
    [IO.File]::WriteAllBytes((Join-Path $dir 'portable_mode_enabled'), (New-Object byte[] 0))
    New-Item -ItemType Directory -Force (Join-Path $dir 'components') | Out-Null
    $rig = New-RigObject $Name $dir (Join-Path $dir 'profile') $builds[$Build].Platform
    Add-RigComponent $rig (Join-Path $bin "$($rig.Platform)\foo_unison_testdriver.dll")
    return $rig
}

function New-InstalledRig {
    param([string]$Name, [string]$Folder)
    $rig = New-RigObject $Name $Folder (Join-Path $env:APPDATA 'foobar2000') 'Win32'
    $rig.Installed = $true
    $script:watch.Add($rig.Exe)
    return $rig
}

function Add-Unison {
    param($Rig)
    Add-RigComponent $Rig (Join-Path $bin "$($Rig.Platform)\foo_unison.dll")
}

function New-Instance {
    param([string]$Name, [string]$Build, [switch]$Plain, [int]$TimeoutSeconds = 60)
    $rig = New-Rig $Name $Build
    if (-not $Plain) { Add-Unison $rig }
    Assert-Rig ((Start-Rig $rig $TimeoutSeconds) -ge 0) "$Name started"
    Assert-Rig (Close-RigFirstRunDialog $rig) "${Name}: closed the first-run appearance dialog"
    return $rig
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

function Test-RigUnison {
    param($Rig)
    foreach ($place in 'components', 'profile\user-components\foo_unison', 'profile\user-components-x64\foo_unison') {
        if (Test-Path -LiteralPath (Join-Path $Rig.Dir "$place\foo_unison.dll")) { return $true }
    }
    foreach ($place in 'user-components\foo_unison', 'user-components-x64\foo_unison') {
        if (Test-Path -LiteralPath (Join-Path $Rig.Profile "$place\foo_unison.dll")) { return $true }
    }
    return $false
}

function Get-RigSetting {
    param($Rig, [string]$Guid)
    $answer = Invoke-Driver $Rig 'advconfig' @($Guid)
    return (Get-Field $answer 'value')
}

function Set-RigSetting {
    param($Rig, [string]$Guid, [string]$Value)
    $answer = Invoke-Driver $Rig 'advconfig' @($Guid, $Value)
    return (@($answer | Where-Object { $_ -eq 'set' }).Count -eq 1 -and (Get-Field $answer 'value') -ceq $Value)
}

function Set-RigDiscovery {
    param($Rig, [int]$Port)
    if (-not (Set-RigSetting $Rig $discoverySetting "$Port")) { throw "$($Rig.Name) did not take the discovery port $Port" }
    $Rig.Discovery = $Port
    [void](Invoke-Driver $Rig 'saveconfig' @() 60)
    $Rig.Ported = $true
}

function Use-RigDiscovery {
    param($Rig)
    if (-not (Test-RigUnison $Rig)) { return }
    $now = Get-RigSetting $Rig $discoverySetting
    if ($now -eq "$($Rig.Discovery)") { $Rig.Ported = $true; return }
    if ($Rig.Ported) { throw "$($Rig.Name) lost its own discovery port: it has $now instead of $($Rig.Discovery)" }
    Set-RigDiscovery $Rig $Rig.Discovery
}

function Start-Rig {
    param($Rig, [int]$TimeoutSeconds = 60)
    $ready = Join-Path $Rig.Driver 'ready'
    Remove-Item -LiteralPath $ready -Force -ErrorAction SilentlyContinue
    $marker = Join-Path $Rig.Profile 'running'
    [void](Wait-RigUntil { Remove-Item -LiteralPath $marker -Force -ErrorAction SilentlyContinue; -not (Test-Path -LiteralPath $marker) } 15)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $Rig.Process = Start-Process $Rig.Exe -WorkingDirectory $Rig.Dir -PassThru
    $Rig.Started = $true
    while (-not (Test-Path -LiteralPath $ready)) {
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
    $elapsed = [int]$watch.ElapsedMilliseconds
    Use-RigDiscovery $Rig
    return $elapsed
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
        Remove-Item -LiteralPath (Join-Path $Rig.Profile 'running') -Force -ErrorAction SilentlyContinue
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

function Restart-Killed {
    param($Rig, [int]$PauseMilliseconds = 500)
    Stop-RigHard $Rig
    Start-Sleep -Milliseconds $PauseMilliseconds
    return (Start-Rig $Rig)
}

function Close-Rigs {
    param([object[]]$Rigs, [int]$Within = 0)
    foreach ($rig in $Rigs) {
        $stopped = Stop-Rig $rig
        Assert-Rig ($stopped.Clean -and ($Within -eq 0 -or $stopped.Milliseconds -lt $Within)) "$($rig.Name) closes cleanly$(if ($Within) { " within $Within ms" }) ($($stopped.Milliseconds) ms, exit code $($stopped.ExitCode))"
        Assert-NoCrash $rig
    }
}

function Get-RigCrashReports {
    param($Rig)
    $folder = Join-Path $Rig.Profile 'crash reports'
    if (-not (Test-Path -LiteralPath $folder)) { return ,@() }
    return ,@(Get-ChildItem -LiteralPath $folder -File | Where-Object { $_.Extension -eq '.txt' })
}

function Assert-NoCrash {
    param($Rig)
    $crashes = Get-RigCrashReports $Rig
    foreach ($crash in $crashes) { Copy-Item -LiteralPath $crash.FullName (Join-Path $script:outFolder "$($Rig.Name)-$($crash.Name)") }
    $Rig.CrashesChecked = $true
    $record = Join-Path $Rig.Driver 'faults.log'
    $faults = Read-RigLines $record
    $stops = @($faults | Where-Object { $_ -match '^\d\d:' -and $_ -notmatch ': E06D7363 at' })
    if ($stops.Count) { Copy-Item -LiteralPath $record (Join-Path $script:outFolder "$($Rig.Name)-faults.txt") }
    foreach ($stop in ($stops | Select-Object -First 5)) {
        $place = [array]::IndexOf([string[]]$faults, $stop)
        foreach ($line in ($faults | Select-Object -Skip $place -First 25)) { Note "$($Rig.Name) fault: $($line -replace "`t", '  ')" }
    }
    Assert-Rig ($crashes.Count -eq 0 -and $stops.Count -eq 0) "$($Rig.Name): no crash report ($($crashes.Count)) and no fault on any of its threads up to the very end ($($stops.Count))"
}

function Invoke-Driver {
    param($Rig, [string]$Verb, [string[]]$Arguments = @(), [int]$TimeoutSeconds = 30)
    $result = Send-Driver $Rig $Verb $Arguments
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while (-not (Test-Path -LiteralPath $result)) {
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
    $lines = $answer.Split([char[]]@("`n"), [StringSplitOptions]::RemoveEmptyEntries)
    Remove-Item -LiteralPath $result -Force -ErrorAction SilentlyContinue
    if ($lines.Count -eq 0) { throw "driver in $($Rig.Name) gave an empty answer to '$Verb'" }
    $head = $lines[0] -split "`t"
    if ($head[0] -ne 'ok') { throw "driver in $($Rig.Name) refused '$Verb': $($lines[0])" }
    $body = New-Object string[] ($lines.Count - 1)
    [Array]::Copy($lines, 1, $body, 0, $body.Length)
    return ,$body
}

function Send-Driver {
    param($Rig, [string]$Verb, [string[]]$Arguments = @())
    $Rig.Counter++
    $name = '{0:D6}' -f $Rig.Counter
    $partial = Join-Path $Rig.Driver "$name.new"
    [IO.File]::WriteAllText($partial, ((@($Verb) + $Arguments) -join "`n"), (New-Object Text.UTF8Encoding $false))
    [IO.File]::Move($partial, (Join-Path $Rig.Driver "$name.cmd"))
    return (Join-Path $Rig.Driver "$name.out")
}

function Get-Field {
    param([string[]]$Lines, [string]$Name)
    foreach ($line in $Lines) {
        $parts = $line -split "`t"
        if ($parts[0] -ceq $Name -and $parts.Count -gt 1) { return $parts[1] }
    }
    return $null
}

function Get-RigProcessIds {
    param($Rig)
    return ,@(Get-Process foobar2000 -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path -eq $Rig.Exe } | ForEach-Object { [uint32]$_.Id })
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

function Invoke-RigButton {
    param($Rig, [string]$TitlePart, [string]$Button)
    foreach ($id in (Get-RigProcessIds $Rig)) {
        if ([RigWindows]::ClickButton($id, $TitlePart, $Button)) { return $true }
    }
    return $false
}

function Close-RigFirstRunDialog {
    param($Rig, [int]$TimeoutSeconds = 25)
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

function Install-UnisonPackage {
    param($Rig, [string]$Shots)
    $firstId = $Rig.Process.Id
    $watch = [Diagnostics.Stopwatch]::StartNew()
    Start-Process $Rig.Exe -ArgumentList '/addcomponent', "`"$package`"" -WorkingDirectory $Rig.Dir
    $asked = Wait-RigUntil { (Get-RigDialogTitles $Rig) -contains $titleInstaller } 15
    Assert-Rig $asked "$($Rig.Name): foobar2000 asks whether to install the package"
    Write-RigWindows $Rig 'install question'
    Save-RigScreenshot (Join-Path $script:outFolder "$Shots-1-question.png")
    Assert-Rig (Invoke-RigButton $Rig $titleInstaller 'Yes') "$($Rig.Name): answered Yes"
    Assert-Rig (Wait-RigUntil { Invoke-RigButton $Rig $titleComponents 'Apply' } 15) "$($Rig.Name): the Components page offers Apply, pressed"
    Start-Sleep -Milliseconds 300
    Save-RigScreenshot (Join-Path $script:outFolder "$Shots-2-after-apply.png")
    $prompted = Wait-RigUntil { @((Get-RigDialogTitles $Rig) | Where-Object { $_ -ne $titleComponents }).Count -gt 0 } 10
    Write-RigWindows $Rig 'after Apply'
    if ($prompted) {
        $title = @((Get-RigDialogTitles $Rig) | Where-Object { $_ -ne $titleComponents })[0]
        Assert-Rig ((Invoke-RigButton $Rig $title 'OK') -or (Invoke-RigButton $Rig $title 'Yes')) "$($Rig.Name): restart prompt '$title' confirmed"
    } else {
        Note "$($Rig.Name): no prompt followed Apply within 10 s (allowed: foobar2000 may restart without asking; the restart is checked next)"
    }
    $restarted = Wait-RigRestarted $Rig $firstId 40
    Assert-Rig $restarted "$($Rig.Name): installed and restarted by itself in $([math]::Round($watch.Elapsed.TotalSeconds, 1)) s"
    if (-not $restarted) {
        Save-RigScreenshot (Join-Path $script:outFolder "$Shots-stuck.png")
        Write-RigWindows $Rig 'stuck'
    }
    return $restarted
}

function Wait-RigRestarted {
    param($Rig, [int]$FirstId, [int]$TimeoutSeconds)
    $ready = Join-Path $Rig.Driver 'ready'
    $restarted = Wait-RigUntil {
        if (-not (Test-Path -LiteralPath $ready)) { return $false }
        $text = ''
        try { $text = [IO.File]::ReadAllText($ready).Trim() } catch { return $false }
        return ($text -ne '' -and $text -ne "$FirstId" -and $null -ne (Get-Process -Id ([int]$text) -ErrorAction SilentlyContinue))
    } $TimeoutSeconds
    if (-not $restarted) { return $false }
    $Rig.Process = Get-Process -Id ([int][IO.File]::ReadAllText($ready).Trim())
    $null = $Rig.Process.Handle
    $Rig.Started = $true
    Start-Sleep -Seconds 1
    Use-RigDiscovery $Rig
    return $true
}

function Open-UnisonPage {
    param($Rig)
    [void](Invoke-Driver $Rig 'preferences' @($pageGuid))
    $id = [uint32]$Rig.Process.Id
    if (Wait-RigUntil { [RigWindows]::FindControl($id, $titlePage, $idRole) -ne [IntPtr]::Zero }) { return $true }
    $open = [RigWindows]::Describe($id, $false) -join ' | '
    $watch = [Diagnostics.Stopwatch]::StartNew()
    [void](Invoke-Driver $Rig 'info' @() 60)
    Note "$($Rig.Name): no page after 10 s, foobar2000 then answered the driver in $($watch.ElapsedMilliseconds) ms, its windows: $open"
    return $false
}

function Close-UnisonPage {
    param($Rig)
    [void](Invoke-RigButton $Rig $titlePage 'Cancel')
    $id = [uint32]$Rig.Process.Id
    return (Wait-RigUntil { [RigWindows]::FindWindow($id, $titlePage) -eq [IntPtr]::Zero } 15)
}

function Push-RigApply {
    param($Rig)
    $pressed = Wait-RigUntil { Invoke-RigButton $Rig $titlePage 'Apply' } 5
    Start-Sleep -Milliseconds 400
    return $pressed
}

function Get-PageText {
    param($Rig, [int]$Id)
    return [RigWindows]::ControlText([uint32]$Rig.Process.Id, $titlePage, $Id)
}

function Set-PageText {
    param($Rig, [int]$Id, [string]$Text)
    return [RigWindows]::SetControlText([uint32]$Rig.Process.Id, $titlePage, $Id, $Text)
}

function Set-PageTyped {
    param($Rig, [int]$Id, [string]$Text)
    return [RigWindows]::ReplaceControlText([uint32]$Rig.Process.Id, $titlePage, $Id, $Text)
}

function Set-PageChecked {
    param($Rig, [int]$Id, [bool]$On)
    return [RigWindows]::SetChecked([uint32]$Rig.Process.Id, $titlePage, $Id, $On)
}

function Set-PageChoice {
    param($Rig, [int]$Id, [int]$Index)
    return [RigWindows]::SelectChoice([uint32]$Rig.Process.Id, $titlePage, $Id, $Index)
}

function Get-PageChoice {
    param($Rig, [int]$Id)
    return [RigWindows]::SelectedChoice([uint32]$Rig.Process.Id, $titlePage, $Id)
}

function Get-PageChoices {
    param($Rig, [int]$Id)
    $process = [uint32]$Rig.Process.Id
    $count = [RigWindows]::ChoiceCount($process, $titlePage, $Id)
    return ,@(for ($i = 0; $i -lt $count; $i++) { [RigWindows]::ChoiceText($process, $titlePage, $Id, $i) })
}

function Push-PageButton {
    param($Rig, [int]$Id)
    return [RigWindows]::ClickControl([uint32]$Rig.Process.Id, $titlePage, $Id)
}

function Get-Status {
    param($Rig)
    return (Get-PageText $Rig $idStatus)
}

function Wait-Status {
    param($Rig, [string]$Pattern, [double]$TimeoutSeconds)
    return (Wait-RigUntil { (Get-Status $Rig) -like $Pattern } $TimeoutSeconds)
}

function Read-Status {
    param($Rig)
    if (-not (Open-UnisonPage $Rig)) { Assert-Rig $false "$($Rig.Name): the page opens to read its status" }
    $text = Get-Status $Rig
    if (-not (Close-UnisonPage $Rig)) { Assert-Rig $false "$($Rig.Name): the page closes after its status was read" }
    return $text
}

function Get-WindowText {
    param($Rig, [string]$Title, [int]$Id)
    return [RigWindows]::ControlText([uint32]$Rig.Process.Id, $Title, $Id)
}

function Get-ListCount {
    param($Rig, [string]$Title, [int]$Id)
    $process = [uint32]$Rig.Process.Id
    $list = [RigWindows]::FindControl($process, $Title, $Id)
    if ($list -ne [IntPtr]::Zero -and [RigScreen]::HasRows($list)) { return [RigScreen]::RowCount($list) }
    return [RigWindows]::ListCount($process, $Title, $Id)
}

function Get-ListNames {
    param($Rig, [string]$Title, [int]$Id)
    $process = [uint32]$Rig.Process.Id
    $list = [RigWindows]::FindControl($process, $Title, $Id)
    if ($list -eq [IntPtr]::Zero) { return ,@() }
    if ([RigScreen]::HasRows($list)) { return ,@((Read-Rows $list) | ForEach-Object { $_.Name }) }
    $count = [RigWindows]::ListCount($process, $Title, $Id)
    return ,@(for ($i = 0; $i -lt $count; $i++) { [RigWindows]::ListText($process, $Title, $Id, $i) })
}

function Select-ListItem {
    param($Rig, [string]$Title, [int]$Id, [int]$Index, [switch]$More)
    $process = [uint32]$Rig.Process.Id
    $list = [RigWindows]::FindControl($process, $Title, $Id)
    if ($list -ne [IntPtr]::Zero -and [RigScreen]::HasRows($list)) { return [RigScreen]::SelectRow($list, $Index, [bool]$More) }
    return [RigWindows]::SelectListItem($process, $Title, $Id, $Index)
}

function Push-WindowButton {
    param($Rig, [string]$Title, [int]$Id)
    return [RigWindows]::ClickControl([uint32]$Rig.Process.Id, $Title, $Id)
}

function Push-AskingButton {
    param($Rig, [string]$Title, [int]$Id, [string]$Answer = '')
    $process = [uint32]$Rig.Process.Id
    if (-not [RigWindows]::PostClick($process, $Title, $Id)) { return $false }
    if (-not $Answer) { return $true }
    return (Wait-RigUntil { [RigWindows]::ClickButtonAnywhere($process, $Answer) } 10)
}

function Read-Question {
    param($Rig, [string]$Answer, [double]$TimeoutSeconds = 6)
    $process = [uint32]$Rig.Process.Id
    if (-not (Wait-RigUntil { [RigScreen]::Question($process) -ne '' } $TimeoutSeconds)) { return '' }
    $text = [RigScreen]::Question($process)
    if (-not [RigWindows]::ClickButtonAnywhere($process, $Answer)) { return '' }
    [void](Wait-RigUntil { [RigScreen]::Question($process) -eq '' } 5)
    return $text
}

function Get-WindowRows {
    param($Rig, [string]$Title, [int]$Id)
    $list = [RigWindows]::FindControl([uint32]$Rig.Process.Id, $Title, $Id)
    if ($list -eq [IntPtr]::Zero) { return ,@() }
    return ,(Read-Rows $list)
}

function Test-WindowOpen {
    param($Rig, [string]$Title)
    return ([RigWindows]::FindWindow([uint32]$Rig.Process.Id, $Title) -ne [IntPtr]::Zero)
}

function Close-RigWindow {
    param($Rig, [string]$Title)
    return [RigWindows]::CloseWindow([uint32]$Rig.Process.Id, $Title)
}

function Open-Options {
    param($Rig)
    if (-not (Push-AskingButton $Rig $titlePage $idOptions)) { return $false }
    return (Wait-RigUntil { Test-WindowOpen $Rig $titleOptions } 10)
}

function Close-Options {
    param($Rig, [string]$Button)
    $pressed = Invoke-RigButton $Rig $titleOptions $Button
    return ($pressed -and (Wait-RigUntil { -not (Test-WindowOpen $Rig $titleOptions) } 10))
}

function Set-Options {
    param($Rig, [bool]$Order, [bool]$Removed, [bool]$Added)
    if (-not (Open-Options $Rig)) { return $false }
    $process = [uint32]$Rig.Process.Id
    $done = [RigWindows]::SetChecked($process, $titleOptions, $idOrder, $Order)
    $done = [RigWindows]::SetChecked($process, $titleOptions, $idRemoved, $Removed) -and $done
    $done = [RigWindows]::SetChecked($process, $titleOptions, $idAdded, $Added) -and $done
    return ((Close-Options $Rig 'OK') -and $done)
}

function Open-Decisions {
    param($Rig)
    Assert-Rig (Open-UnisonPage $Rig) "$($Rig.Name): the page opens"
    Assert-Rig (Push-AskingButton $Rig $titlePage $idDecisions) "$($Rig.Name): Decisions pressed"
    Assert-Rig (Wait-RigUntil { (Get-ListCount $Rig $titleDecisions $idClashList) -ge 0 } 10) "$($Rig.Name): the decisions window opened"
    Assert-Rig (Close-UnisonPage $Rig) "$($Rig.Name): the page closes"
    [void][RigScreen]::Front([RigWindows]::FindWindow([uint32]$Rig.Process.Id, $titleDecisions))
}

function Close-Decisions {
    param($Rig)
    [void](Invoke-RigButton $Rig $titleDecisions 'Close')
    return (Wait-RigUntil { (Get-ListCount $Rig $titleDecisions $idClashList) -lt 0 } 5)
}

function Get-Clashes {
    param($Rig)
    return (Get-ListCount $Rig $titleDecisions $idClashList)
}

function Get-Skipped {
    param($Rig)
    return (Get-ListCount $Rig $titleDecisions $idSkippedList)
}

function Get-SkippedNames {
    param($Rig)
    return ,(Get-ListNames $Rig $titleDecisions $idSkippedList)
}

function Push-Answer {
    param($Rig, [int]$List, [int]$Index, [int]$Button)
    return ((Select-ListItem $Rig $titleDecisions $List $Index) -and (Push-WindowButton $Rig $titleDecisions $Button))
}

function Push-AnswerFor {
    param($Rig, [int]$List, [string]$Name, [int]$Button)
    $place = [array]::IndexOf([string[]](Get-ListNames $Rig $titleDecisions $List), $Name)
    if ($place -lt 0) { return $false }
    return (Push-Answer $Rig $List $place $Button)
}

function Get-DeleteQuestion {
    param($Rig)
    $text = Get-WindowText $Rig $titleDecisions $idDeleteText
    $names = Get-ListNames $Rig $titleDecisions $idDeleteList
    if ($names.Count -eq 0) { return $text }
    return $text + ' ' + (@($names | ForEach-Object { '"' + $_ + '"' }) -join ', ')
}

function Set-Leader {
    param($Rig, [int]$Port, [string]$Name = '', [string]$Key = '')
    Assert-Rig (Open-UnisonPage $Rig) "$($Rig.Name): the page opens"
    $done = (Set-PageChoice $Rig $idRole $roleLeader) -and (Set-PageText $Rig $idPort "$Port")
    if ($Name) { $done = (Set-PageText $Rig $idName $Name) -and $done }
    if ($Key) { $done = (Set-PageText $Rig $idKey $Key) -and $done }
    Assert-Rig ($done -and (Push-RigApply $Rig)) "$($Rig.Name): Leader on port $Port applied$(if ($Name) { ", named $Name" })"
    Assert-Rig (Wait-Status $Rig ($say.Listening -f $Port) 30) "$($Rig.Name) listens: '$(Get-Status $Rig)'"
    Assert-Rig (Close-UnisonPage $Rig) "$($Rig.Name): the page closes"
    Add-KnownLeader $Port $Name
}

function Add-KnownLeader {
    param([int]$Port, [string]$Name = '')
    $script:leaders[$Port] = if ($Name) { $Name } else { $env:COMPUTERNAME }
}

function Enter-Address {
    param($Rig, [string]$Address)
    return ((Set-PageChoice $Rig $idMain 0) -and (Set-PageText $Rig $idAddress $Address))
}

function Assert-Follows {
    param($Rig, [string]$Address, [double]$TimeoutSeconds = 40)
    $port = [int]($Address -replace '^.*:', '')
    if (-not $script:leaders.ContainsKey($port)) { throw "no leader of this run listens on port $port" }
    Assert-Rig (Wait-Status $Rig $say.Connected $TimeoutSeconds) "$($Rig.Name) follows: '$(Get-Status $Rig)'"
    $status = Get-Status $Rig
    $right = $status -like ($say.ConnectedTo -f $script:leaders[$port])
    Assert-Rig $right "$($Rig.Name) follows this run's own leader '$($script:leaders[$port])'"
    if ($status -like $say.Connected -and -not $right) {
        [void](Set-PageChoice $Rig $idRole $roleOff)
        [void](Push-RigApply $Rig)
        throw "$($Rig.Name) followed a leader that is not of this run: '$status'"
    }
}

function Set-Follower {
    param($Rig, [int]$Port, [string]$At = '127.0.0.1', [string]$Name = '', [string]$Key = '', [switch]$Quick, [switch]$KeepPage)
    $address = "${At}:$Port"
    Assert-Rig (Open-UnisonPage $Rig) "$($Rig.Name): the page opens"
    $done = Set-PageChoice $Rig $idRole $roleFollower
    if (-not $Quick) { Start-Sleep -Seconds 3 }
    $done = (Enter-Address $Rig $address) -and $done
    if ($Name) { $done = (Set-PageText $Rig $idName $Name) -and $done }
    if ($Key) { $done = (Set-PageText $Rig $idKey $Key) -and $done }
    Assert-Rig ($done -and (Push-RigApply $Rig)) "$($Rig.Name): Follower of $address applied"
    Assert-Follows $Rig $address
    if (-not $KeepPage) { Assert-Rig (Close-UnisonPage $Rig) "$($Rig.Name): the page closes" }
}

function Wait-Follows {
    param($Rig, [double]$TimeoutSeconds = 40)
    Assert-Rig (Open-UnisonPage $Rig) "$($Rig.Name): the page opens"
    Assert-Rig (Wait-Status $Rig $say.Connected $TimeoutSeconds) "$($Rig.Name) follows again: '$(Get-Status $Rig)'"
    Assert-Rig (Close-UnisonPage $Rig) "$($Rig.Name): the page closes"
}

function Assert-Mirrors {
    param($Leader, $Follower, [string]$What, [double]$TimeoutSeconds = 30, [string[]]$Absent = @())
    $script:mirrorsDiffer = 'never compared'
    $same = Wait-RigUntil { $script:mirrorsDiffer = Get-MirrorDifference $Leader $Follower $Absent; $script:mirrorsDiffer -eq '' } $TimeoutSeconds
    Assert-Rig $same "$($Follower.Name): $What$(Show-Difference $script:mirrorsDiffer)"
}

function Start-Following {
    param($Leader, [object[]]$Followers, [int]$Port, [string[]]$Absent = @())
    Set-Leader $Leader $Port
    foreach ($follower in $Followers) {
        $follower.Own = Get-Lists $follower
        Set-Follower $follower $Port
    }
    foreach ($follower in $Followers) { Assert-Mirrors $Leader $follower 'every playlist of the leader arrived' 40 $Absent }
}

function Set-RoleOff {
    param($Rig)
    Assert-Rig (Open-UnisonPage $Rig) "$($Rig.Name): the page opens"
    Assert-Rig ((Set-PageChoice $Rig $idRole $roleOff) -and (Push-RigApply $Rig)) "$($Rig.Name): Off applied"
    Assert-Rig (Close-UnisonPage $Rig) "$($Rig.Name): the page closes"
}

function Select-RigLeader {
    param($Rig, [string]$Name, [double]$TimeoutSeconds = 10)
    $script:choiceSeen = @()
    $script:choicePlace = -1
    [void](Wait-RigUntil {
        $script:choiceSeen = Get-PageChoices $Rig $idMain
        for ($i = 1; $i -lt $script:choiceSeen.Count; $i++) {
            if ($script:choiceSeen[$i] -notmatch $say.ChoiceFound) { continue }
            if ($Matches['name'] -like $Name -and (Test-RigHost $Matches['address'])) { $script:choicePlace = $i; return $true }
        }
        return $false
    } $TimeoutSeconds)
    if ($script:choicePlace -lt 1) { throw "$($Rig.Name): this run's leader '$Name' is not in the list of leaders found, which holds: $($script:choiceSeen -join ' | ')" }
    if (-not (Set-PageChoice $Rig $idMain $script:choicePlace)) { throw "$($Rig.Name): the leader '$Name' could not be picked" }
    return $script:choiceSeen[$script:choicePlace]
}

function Invoke-Client {
    param([string[]]$Arguments, [string]$Platform = 'x64')
    $exe = Join-Path $bin "$Platform\unison_client.exe"
    $output = @(& $exe @Arguments)
    return ,@($output | ForEach-Object { "$_" })
}

function Start-Client {
    param([string[]]$Arguments, [string]$OutFile, [string]$Platform = 'x64')
    $exe = Join-Path $bin "$Platform\unison_client.exe"
    return (Start-Process $exe -ArgumentList $Arguments -RedirectStandardOutput $OutFile -WindowStyle Hidden -PassThru)
}

function Find-Leaders {
    param([int]$WaitMilliseconds = 1000)
    $found = Invoke-Client @('discover', "$($script:discovery)", "$WaitMilliseconds")
    return ,@($found | Where-Object { $_ -like "A`t*" })
}

function Get-SharedLists {
    param([string]$Address, [int]$Port)
    $file = Join-Path $script:outFolder 'shared.txt'
    $result = Invoke-Client @('fetch', $Address, "$Port", $file)
    if (@($result | Where-Object { $_ -like "result`tok*" }).Count -ne 1) { return $null }
    return ,@((Read-Lists ([IO.File]::ReadAllLines($file))) | Where-Object { $ignored -notcontains $_.Name.ToLowerInvariant() })
}

function Read-RigLines {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return ,@() }
    $stream = New-Object IO.FileStream($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]'ReadWrite, Delete'))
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

function Read-Lists {
    param([string[]]$Lines)
    return ,([RigDump]::Read($Lines, $mirrorProperty, $leaderIdProperty))
}

function Get-Lists {
    param($Rig, [int]$TimeoutSeconds = 120)
    $lines = Invoke-Driver $Rig 'dump' @($mirrorProperty, $leaderIdProperty) $TimeoutSeconds
    return ,(Read-Lists $lines)
}

function Get-Heads {
    param($Rig)
    $lines = Invoke-Driver $Rig 'list' @($mirrorProperty, $leaderIdProperty) 60
    return ,(Read-Lists $lines)
}

function Select-Lists {
    param($Lists, [string]$Name, [string]$Kind = 'any')
    return ,@($Lists | Where-Object { $_.Name -ceq $Name -and ($Kind -eq 'any' -or $_.Mirror -eq ($Kind -eq 'mirror')) })
}

function Find-Lists {
    param($Rig, [string]$Name, [ValidateSet('any', 'mirror', 'own')][string]$Kind = 'any')
    return ,(Select-Lists (Get-Lists $Rig) $Name $Kind)
}

function Get-List {
    param($Rig, [string]$Name, [ValidateSet('any', 'mirror', 'own')][string]$Kind = 'any')
    $found = Find-Lists $Rig $Name $Kind
    if ($found.Count -eq 0) { return $null }
    return $found[0]
}

function Find-Index {
    param($Rig, [string]$Name, [ValidateSet('any', 'mirror', 'own')][string]$Kind = 'any')
    $found = Select-Lists (Get-Heads $Rig) $Name $Kind
    if ($found.Count -eq 0) { throw "no playlist $Name on $($Rig.Name)" }
    return $found[0].Index
}

function Test-List {
    param($Rig, [string]$Name, [ValidateSet('any', 'mirror', 'own')][string]$Kind = 'any')
    return ((Select-Lists (Get-Heads $Rig) $Name $Kind).Count -gt 0)
}

function Get-Count {
    param($Rig, [string]$Name)
    $found = Select-Lists (Get-Heads $Rig) $Name
    if ($found.Count -eq 0) { return -1 }
    return $found[0].Count
}

function Get-LocalCopies {
    param($Rig)
    return ,@((Get-Heads $Rig) | Where-Object { $_.Name -like '*(local*' -and -not $_.Mirror } | ForEach-Object { "$($_.Name) ($($_.Count) tracks)" })
}

function Tracks {
    param([string]$Folder, [int[]]$Numbers)
    return @($Numbers | ForEach-Object { "file://D:\Music\$Folder\{0:D2}.flac" -f $_ })
}

function Mine {
    param([string]$Name)
    return "file://D:\Music\Mine\$Name.flac"
}

function Short {
    param($Paths)
    return (@($Paths | ForEach-Object {
        $parts = @($_ -split '[\\/]')
        $file = [IO.Path]::GetFileNameWithoutExtension($parts[-1])
        if ($parts.Count -gt 1) { "$($parts[-2]) $file" } else { $file }
    }) -join ', ')
}

function Add-Items {
    param($Rig, $Index, [string[]]$Paths, [string]$At = 'end')
    if ($Paths.Count -eq 0) { return }
    [void](Invoke-Driver $Rig 'additems' (@("$Index", $At) + @($Paths | ForEach-Object { "0`t$_" })) 120)
}

function Add-Paths {
    param($Rig, $Index, [string[]]$Paths, [int]$TimeoutSeconds = 180)
    $file = Join-Path $script:outFolder 'paths.txt'
    [IO.File]::WriteAllLines($file, $Paths, (New-Object Text.UTF8Encoding $false))
    $answer = Invoke-Driver $Rig 'additemsfile' @("$Index", 'end', $file) $TimeoutSeconds
    Remove-Item -LiteralPath $file -Force
    if ((Get-Field $answer 'inserted') -ne "$($Paths.Count)") { throw "$($Rig.Name) took $(Get-Field $answer 'inserted') of $($Paths.Count) paths" }
    return $answer
}

function Add-Playlist {
    param($Rig, [string]$Name, [string[]]$Paths = @())
    $index = (Invoke-Driver $Rig 'create' @($Name))[0]
    if ($Paths.Count -gt 200) { [void](Add-Paths $Rig $index $Paths) } else { Add-Items $Rig $index $Paths }
    return $index
}

function Add-Sets {
    param($Rig, [int]$Playlists, [int]$Each)
    for ($p = 0; $p -lt $Playlists; $p++) {
        $paths = for ($i = 0; $i -lt $Each; $i++) { 'file://D:\Music\Set {0:D2}\Disc {1}\{2:D5} Song {3:D7}.flac' -f $p, ($i % 9 + 1), ($i + 1), ($p * 100000 + $i) }
        [void](Add-Playlist $Rig ('Set {0:D2}' -f $p) $paths)
    }
}

function Add-SampleSet {
    param($Rig)
    [void](Add-Playlist $Rig 'Rock' @('file://D:\Music\Rock\01.flac', 'file://D:\Music\Rock\02.flac', 'file://D:\Music\Rock\03.flac'))
    [void](Add-Playlist $Rig ("T" + [char]0x00EB + "st " + [char]0x6D4B + [char]0x8BD5) @(("file://D:\Music\" + [char]0x00FC + "ml\" + [char]0x6D4B + ".flac"), 'file://\\server\share\x.mp3'))
    [void](Add-Playlist $Rig 'Empty')
    [void](Add-Playlist $Rig 'Twin' @('file://D:\Music\Twin\a.flac'))
    [void](Add-Playlist $Rig 'Twin' @('file://D:\Music\Twin\b.flac', 'file://D:\Music\Twin\c.flac'))
    [void](Add-Playlist $Rig 'Selection' @('file://D:\Music\Rock\01.flac'))
    $smart = Add-Playlist $Rig 'Smart'
    [void](Invoke-Driver $Rig 'autoplaylist' @("$smart", 'artist HAS a'))
    $big = for ($i = 0; $i -lt 20000; $i++) { 'file://D:\Music\Artist {0:D3}\Album {1:D2}\{2:D2} - Track {3:D5}.flac' -f ($i % 300), ($i % 23), ($i % 17 + 1), $i }
    [void](Add-Playlist $Rig 'Big' $big)
}

function Seen {
    param($List)
    if (-not $List) { return 'missing' }
    return "$(Short $List.Paths)$(if (-not $List.Mirror) { ' (not a mirror)' })"
}

function Test-Same {
    param($List, [string[]]$Expected, [string]$Kind)
    return ($null -ne $List -and $List.Mirror -eq ($Kind -eq 'mirror') -and (($List.Paths -join '|') -ceq ($Expected -join '|')))
}

function Assert-List {
    param($Rig, [string]$Name, [string[]]$Expected, [string]$What, [double]$TimeoutSeconds = 20, [string]$Kind = 'mirror')
    $script:listSeen = $null
    $same = Wait-RigUntil {
        $lists = Find-Lists $Rig $Name $Kind
        $script:listSeen = if ($lists.Count) { $lists[0] } else { Get-List $Rig $Name }
        Test-Same $script:listSeen $Expected $Kind
    } $TimeoutSeconds
    Assert-Rig $same "$($Rig.Name): $What ($(Seen $script:listSeen))"
}

function Assert-Stays {
    param($Rig, [string]$Name, [string[]]$Expected, [string]$What, [double]$Seconds = 7, [string]$Kind = 'mirror')
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $changed = ''
    do {
        $list = Get-List $Rig $Name
        if (-not (Test-Same $list $Expected $Kind)) { $changed = "after $([int]$watch.ElapsedMilliseconds) ms: $(Seen $list)"; break }
        Start-Sleep -Milliseconds 300
    } while ($watch.Elapsed.TotalSeconds -lt $Seconds)
    $list = Get-List $Rig $Name
    Assert-Rig ((-not $changed) -and (Test-Same $list $Expected $Kind)) "$($Rig.Name): $What ($(if ($changed) { "changed $changed, now $(Seen $list)" } else { Seen $list }))"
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

function Get-RigListText {
    param($List)
    return "'$($List.Name)' ($($List.Paths.Count) entries)"
}

function Test-RigWhole {
    param($Lists)
    return (@($Lists | Where-Object { -not $_.PSObject.Properties['Entries'] }).Count -eq 0)
}

function Get-RigListKey {
    param($List, [bool]$Whole)
    if ($Whole) { return $List.Name + "`n" + ($List.Entries -join "`n") }
    return $List.Name + "`n" + ($List.Paths -join "`n")
}

function Compare-RigLists {
    param($Expected, $Actual, [switch]$InOrder, [string[]]$MayBeGone = @())
    $wanted = @($Expected | Where-Object { $null -ne $_ })
    $found = @($Actual | Where-Object { $null -ne $_ })
    $whole = (Test-RigWhole $wanted) -and (Test-RigWhole $found)
    $left = New-Object 'System.Collections.Generic.Dictionary[string,int]' ([StringComparer]::Ordinal)
    $foundKeys = @($found | ForEach-Object { Get-RigListKey $_ $whole })
    foreach ($key in $foundKeys) {
        if ($left.ContainsKey($key)) { $left[$key] = $left[$key] + 1 } else { $left[$key] = 1 }
    }
    $kept = New-Object System.Collections.Generic.List[string]
    $missing = New-Object System.Collections.Generic.List[string]
    foreach ($list in $wanted) {
        $key = Get-RigListKey $list $whole
        if ($left.ContainsKey($key) -and $left[$key] -gt 0) {
            $left[$key] = $left[$key] - 1
            $kept.Add($key)
        } elseif ($MayBeGone -cnotcontains $list.Name) {
            $missing.Add((Get-RigListText $list))
        }
    }
    $extra = New-Object System.Collections.Generic.List[string]
    for ($i = 0; $i -lt $found.Count; $i++) {
        if ($left[$foundKeys[$i]] -gt 0) {
            $left[$foundKeys[$i]] = $left[$foundKeys[$i]] - 1
            $extra.Add((Get-RigListText $found[$i]))
        }
    }
    $problems = New-Object System.Collections.Generic.List[string]
    if ($missing.Count -gt 0) { $problems.Add("missing $($missing -join ', ')") }
    if ($extra.Count -gt 0) { $problems.Add("not expected $($extra -join ', ')") }
    if ($problems.Count -eq 0 -and $InOrder) {
        for ($i = 0; $i -lt $found.Count; $i++) {
            if ($foundKeys[$i] -cne $kept[$i]) {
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

function Get-OwnDifference {
    param($Rig)
    $lists = Get-Lists $Rig
    $mirrorNames = [string[]]@($lists | Where-Object { $_.Mirror } | ForEach-Object { $_.Name })
    return (Compare-RigLists $Rig.Own @($lists | Where-Object { -not $_.Mirror }) -MayBeGone $mirrorNames)
}

function Assert-NoCopies {
    param($Rig, [string]$What)
    $copies = Get-OwnDifference $Rig
    Assert-Rig ($copies -eq '') "$($Rig.Name): $What, and besides the mirrors there are only its own playlists$(Show-Difference $copies)"
}

function Get-MirrorDifference {
    param($Leader, $Follower, [string[]]$Absent = @(), [string]$Skip = '')
    $keys = {
        param($lists, [string]$skipped)
        $made = [string[]]@($lists | ForEach-Object { $_.Name + "`n" + ((@($_.Paths) | Where-Object { -not $skipped -or $_ -cne $skipped }) -join "`n") })
        [Array]::Sort($made, [StringComparer]::Ordinal)
        return ,$made
    }
    $expected = & $keys @((Get-Lists $Leader) | Where-Object { $Absent -cnotcontains $_.Name }) ''
    $mirrors = & $keys @((Get-Lists $Follower) | Where-Object { $_.Mirror -and $Absent -cnotcontains $_.Name }) $Skip
    if ($expected.Count -ne $mirrors.Count) { return "the leader has $($expected.Count) playlists, the follower mirrors $($mirrors.Count)" }
    for ($i = 0; $i -lt $expected.Count; $i++) {
        if ($expected[$i] -cne $mirrors[$i]) { return "differs at '$(($expected[$i] -split "`n")[0])' against '$(($mirrors[$i] -split "`n")[0])'" }
    }
    return ''
}

function Get-ConsoleLines {
    param($Rig, [string]$Pattern = '*', [switch]$Clear)
    $lines = if ($Clear) { Invoke-Driver $Rig 'console' @('clear') } else { Invoke-Driver $Rig 'console' }
    return ,@($lines | Where-Object { $_.StartsWith("L`t") } | ForEach-Object { $_.Substring(2) } | Where-Object { $_ -like $Pattern })
}

function Get-LineCount {
    param($Rig, [string]$Pattern)
    return (Get-ConsoleLines $Rig $Pattern).Count
}

function Get-RigProfileState {
    param($Rig)
    $state = @{}
    Get-ChildItem -LiteralPath $Rig.Profile -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notlike '*\unison-testdriver\*' -and $_.Name -ne 'running' } | ForEach-Object {
        $state[$_.FullName.Substring($Rig.Profile.Length + 1)] = "$($_.Length)|$($_.LastWriteTimeUtc.Ticks)"
    }
    return $state
}

function Compare-ProfileState {
    param($Before, $After)
    $changed = @()
    foreach ($key in $After.Keys) { if (-not $Before.ContainsKey($key) -or $Before[$key] -ne $After[$key]) { $changed += $key } }
    foreach ($key in $Before.Keys) { if (-not $After.ContainsKey($key)) { $changed += "$key (gone)" } }
    return ,@($changed | Sort-Object)
}

function Get-Backups {
    param($Rig)
    $folders = New-Object System.Collections.Generic.List[object]
    $loose = New-Object System.Collections.Generic.List[string]
    $state = 'folder'
    $current = $null
    $file = $null
    foreach ($line in (Invoke-Driver $Rig 'backups' @() 120)) {
        $parts = $line -split "`t"
        switch -CaseSensitive ($parts[0]) {
            'R' { $state = $parts[1] }
            'B' {
                $current = [pscustomobject]@{ Name = $parts[1]; Files = New-Object System.Collections.Generic.List[object]; Others = New-Object System.Collections.Generic.List[string] }
                $folders.Add($current)
                $file = $null
            }
            'F' {
                $file = [pscustomobject]@{ Name = $parts[1]; Count = [int]$parts[2]; Problem = $parts[3]; Entries = New-Object System.Collections.Generic.List[string]; Paths = New-Object System.Collections.Generic.List[string] }
                $current.Files.Add($file)
            }
            'E' { if ($file) { $file.Entries.Add($line); $file.Paths.Add([RigDump]::PathOf($line)) } }
            'O' { if ($current) { $current.Others.Add($parts[1]) } else { $loose.Add($parts[1]) } }
        }
    }
    return [pscustomobject]@{ State = $state; Folders = $folders.ToArray(); Loose = $loose.ToArray() }
}

function Find-Backups {
    param($Rig, [string]$Why)
    $pattern = '^\d{4}-\d{2}-\d{2} \d{2}-\d{2}-\d{2} ' + [regex]::Escape($Why) + '( \(\d+\))?$'
    return ,@((Get-Backups $Rig).Folders | Where-Object { $_.Name -match $pattern })
}

function Get-BackupNames {
    param($Rig, [string]$Pattern = '*')
    $folder = Join-Path $Rig.Profile 'unison-backups'
    if (-not (Test-Path -LiteralPath $folder -PathType Container)) { return ,@() }
    return ,@(Get-ChildItem -LiteralPath $folder -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -like $Pattern } | ForEach-Object { $_.Name })
}

function New-Wav {
    param([string]$Path, [double]$Seconds, [int]$Tone = 0)
    [RigSound]::Write($Path, $Seconds, $Tone)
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

function Save-Screen {
    param([string]$Name)
    Start-Sleep -Milliseconds 600
    Save-RigScreenshot (Join-Path $script:outFolder "$Name.png")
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

function Close-Menus {
    for ($i = 0; $i -lt 4; $i++) {
        if ([RigScreen]::Menus().Count -eq 0) { return }
        [System.Windows.Forms.SendKeys]::SendWait('{ESC}')
        Start-Sleep -Milliseconds 250
    }
}

function Open-Panel {
    param($Rig)
    $id = [uint32]$Rig.Process.Id
    if (-not (Test-WindowOpen $Rig $titlePanel)) {
        [void](Invoke-Driver $Rig 'mainmenuname' @($titlePanel))
        [void](Wait-RigUntil { Test-WindowOpen $Rig $titlePanel } 10)
    }
    $window = [RigWindows]::FindWindow($id, $titlePanel)
    if ($window -ne [IntPtr]::Zero) {
        [RigScreen]::Place($window, 120, 60, 520, 560)
        Start-Sleep -Milliseconds 400
        [void][RigScreen]::Front($window)
    }
    return $window
}

function Close-Panel {
    param($Rig)
    Close-Menus
    [void](Close-RigWindow $Rig $titlePanel)
    Start-Sleep -Milliseconds 400
}

function Read-Rows {
    param([IntPtr]$Window)
    return ,@([RigScreen]::Rows($Window) | ForEach-Object {
        $p = $_ -split "`t"
        $where = @($p[2] -split ',' | ForEach-Object { [int]$_ })
        [pscustomobject]@{ Name = $p[0]; Description = $p[1]; Left = $where[0]; Top = $where[1]; Width = $where[2]; Height = $where[3]; State = $p[3] }
    })
}

function Get-PanelRows {
    param([IntPtr]$Window)
    $list = [RigScreen]::Child($Window, 'libPPUI:CListControl')
    if ($list -eq [IntPtr]::Zero) { return ,@() }
    return ,(Read-Rows $list)
}

function Get-Sync {
    param($Row)
    foreach ($part in ($Row.Description -split '; ')) {
        if ($part.StartsWith('Sync: ')) { return $part.Substring(6) }
    }
    return ''
}

function Get-RowPoint {
    param($Window, [string]$Name)
    $row = @((Get-PanelRows $window) | Where-Object { $_.Name -ceq $name })
    if ($row.Count -eq 0) { return $null }
    $header = [RigScreen]::Bounds([RigScreen]::Child($window, 'SysHeader32'))
    if ($header.Count -lt 4) { return $null }
    return @(($header[0] + 40), ($row[0].Top + [int]($row[0].Height / 2)))
}

function Open-Menu {
    param($Rig, $Window, [string]$What, [int]$X, [int]$Y)
    Close-Menus
    if (-not [RigScreen]::Front($window)) { Note "$($rig.Name): the panel is not in front before the menu on ${what}: $([RigScreen]::Foreground())" }
    $refused = [RigScreen]::RightClick($window, $x, $y)
    if ($refused) {
        Note "$($rig.Name): right-click on $what at $x,$y not sent: $refused"
        return ,@()
    }
    [void](Wait-RigUntil { [RigScreen]::Menus().Count -gt 0 } 5)
    Start-Sleep -Milliseconds 300
    $items = @([RigScreen]::Menus())
    foreach ($item in $items) { Note "$($rig.Name) menu on ${what}: $item" }
    return ,$items
}

function Open-RowMenu {
    param($Rig, $Window, [string]$Name)
    $point = Get-RowPoint $window $name
    if (-not $point) { Note "$($rig.Name): no row '$name' in the panel"; return ,@() }
    return ,(Open-Menu $rig $window "'$name'" $point[0] $point[1])
}

function Get-ItemFlags {
    param($Items, [string]$Text)
    $line = @($items | Where-Object { $_ -match "^\d+: \[$([regex]::Escape($text))\]" })
    if ($line.Count -eq 0) { return $null }
    return ($line[0] -replace '^\d+: \[[^\]]*\] ?', '')
}

function Get-ItemPlace {
    param($Items, [string]$Text)
    $line = @($items | Where-Object { $_ -match "^\d+: \[$([regex]::Escape($text))\]" })
    if ($line.Count -eq 0) { return -1 }
    return [int]($line[0] -replace ':.*$', '')
}

function Test-Offered {
    param($Items, [bool]$Enabled, [string]$Text = $menuRevert)
    $flags = Get-ItemFlags $items $Text
    if ($null -eq $flags) { return $false }
    if ($enabled) { return ($flags -notmatch 'grayed|disabled') }
    return ($flags -match 'grayed')
}

function Invoke-MenuItem {
    param([string]$Text)
    for ($i = 0; $i -lt 20; $i++) {
        $items = @([RigScreen]::Menus())
        if ($items.Count -eq 0) { return $false }
        $lit = @($items | Where-Object { $_ -match 'hilite' })
        if ($lit.Count -gt 0 -and $lit[0] -match "^\d+: \[$([regex]::Escape($text))\]") {
            [System.Windows.Forms.SendKeys]::SendWait('{ENTER}')
            Start-Sleep -Milliseconds 500
            return ([RigScreen]::Menus().Count -eq 0)
        }
        [System.Windows.Forms.SendKeys]::SendWait('{DOWN}')
        Start-Sleep -Milliseconds 150
    }
    Close-Menus
    return $false
}

function Select-Rows {
    param($Rig, $Window, [string[]]$Names)
    [void][RigScreen]::Front($window)
    $first = $true
    foreach ($name in $names) {
        $point = Get-RowPoint $window $name
        if (-not $point) { Note "$($rig.Name): no row '$name' to select"; return $false }
        $refused = if ($first) { [RigScreen]::Click($window, $point[0], $point[1]) } else { [RigScreen]::CtrlClick($window, $point[0], $point[1]) }
        if ($refused) { Note "$($rig.Name): the click on '$name' was not sent: $refused"; return $false }
        $first = $false
        Start-Sleep -Milliseconds 700
    }
    return $true
}

function Test-Column {
    param([string]$Label, [string]$When, [IntPtr]$Window, [hashtable]$Expected)
    [void](Wait-RigUntil {
        $rows = Get-PanelRows $Window
        foreach ($key in $Expected.Keys) {
            $row = @($rows | Where-Object { $_.Name -ceq $key })
            if ($row.Count -eq 0 -or (Get-Sync $row[0]) -cne $Expected[$key]) { return $false }
        }
        return $true
    } 15)
    $rows = Get-PanelRows $Window
    foreach ($row in $rows) { Write-RigDetail "$Label $When row: [$($row.Name)] $($row.Description) at $($row.Left),$($row.Top),$($row.Width),$($row.Height)" }
    foreach ($key in $Expected.Keys) {
        $row = @($rows | Where-Object { $_.Name -ceq $key })
        $seen = if ($row.Count -gt 0) { Get-Sync $row[0] } else { '(no row)' }
        Assert-Rig ($seen -ceq $Expected[$key]) "$Label ${When}: the Sync column of '$key' says '$($Expected[$key])' (seen '$seen')"
    }
}

Export-ModuleMember -Function * -Variable root, cache, bin, package, rigFolder, builds, id*, role*, title*, pageGuid, panelClass, *Property, *Setting, productPort, ignored, defaultIgnore, menu*, sync, reason, say, failureLines

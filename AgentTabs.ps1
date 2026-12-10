#Requires -Version 5.1
<#
  Agent Tabs
  Lists your projects; click to open Claude Code in a tab inside the launcher
  (a conhost window docked into the tab), or optionally in an external Windows Terminal.
  Each tab can be split into side-by-side / stacked panes, one Claude session per pane.
  Config is stored in %APPDATA%\AgentTabs\config.json

  "AgentTabs.ps1 open <folder>" (or "AgentTabs.exe open <folder>") opens the folder in a new tab of the
  running launcher and prints the result, e.g. from a Claude session you're driving with Remote Control.
#>

# "open <folder>": resolved now, against the caller's current directory
$script:OpenRequest = $null
$script:ScriptPath  = $PSCommandPath
if ($args.Count -gt 0) {
    if ($args[0] -ne 'open' -or $args.Count -ne 2) { [Console]::Error.WriteLine('Usage: AgentTabs open <folder>'); exit 2 }
    $path = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($args[1]).TrimEnd('\')
    if ($path -match ':$') { $path += '\' }   # keep a drive root as "C:\", not "C:" (the current folder on C:)
    $script:OpenRequest = $path
}

# The launcher runs without a visible console, so a failure before the window appears would be silent:
# log it and say so. (Errors inside UI event handlers don't reach this trap; WinForms reports those.)
trap {
    $log = Join-Path $env:LOCALAPPDATA 'AgentTabs\error.log'
    try {
        New-Item -ItemType Directory -Force -Path (Split-Path $log) | Out-Null
        "[$(Get-Date -Format s)] $_`r`n$($_.ScriptStackTrace)`r`n" | Out-File -LiteralPath $log -Append -Encoding UTF8
    } catch { }
    if ($script:OpenRequest) { [Console]::Error.WriteLine("Agent Tabs: $_"); exit 1 }   # a command line call: no dialog to wait on
    Add-Type -AssemblyName System.Windows.Forms
    [System.Windows.Forms.MessageBox]::Show("Agent Tabs could not start:`n`n$_`n`nDetails: $log",
        'Agent Tabs', 'OK', 'Error') | Out-Null
    exit 1
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# Compiling the C# below takes ~0.45 s, so a compiled copy is cached in %LOCALAPPDATA%\AgentTabs\types,
# named after a hash of the source. Windows Defender scans a new DLL for several seconds the first time it's
# loaded, so a missing copy is built and loaded once by a hidden background process (Start-TypeCacheWarmer)
# and only used from the next start on, once it's marked .ready. Until then the source is compiled in memory.
$TypeCache = Join-Path $env:LOCALAPPDATA 'AgentTabs\types'
$script:TypeFiles = @()
function Import-Type($Name, $TypeDefinition) {
    $sha  = [System.Security.Cryptography.SHA256]::Create()
    $hash = -join ($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($TypeDefinition))[0..7] | ForEach-Object { $_.ToString('x2') })
    $dll  = Join-Path $TypeCache "$Name-$hash.dll"
    $script:TypeFiles += "$Name-$hash"
    if (Test-Path -LiteralPath "$dll.ready") {
        try { Add-Type -Path $dll; return } catch { }   # fall back to compiling
    }
    Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition $TypeDefinition
    try {
        New-Item -ItemType Directory -Force -Path $TypeCache | Out-Null
        [System.IO.File]::WriteAllText("$dll.cs", $TypeDefinition)   # picked up by the warmer
        $script:WarmTypes = $true
    } catch { }
}

# Builds and loads the queued .cs files in a windowless background process, then tidies stale copies.
function Start-TypeCacheWarmer {
    if (-not $script:WarmTypes) { return }
    $keep = ($script:TypeFiles | ForEach-Object { "'$_'" }) -join ','
    $cmd = @"
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
`$dir = '$($TypeCache -replace "'", "''")'
foreach (`$cs in Get-ChildItem -LiteralPath `$dir -Filter *.dll.cs) {
    `$dll = `$cs.FullName.Substring(0, `$cs.FullName.Length - 3)
    try {
        Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition ([IO.File]::ReadAllText(`$cs.FullName)) -OutputAssembly `$dll -OutputType Library
        Add-Type -Path `$dll
        New-Item -ItemType File -Force -Path "`$dll.ready" | Out-Null
    } catch { Remove-Item -LiteralPath `$dll -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath `$cs.FullName -ErrorAction SilentlyContinue
}
`$keep = @($keep)
Get-ChildItem -LiteralPath `$dir -File | Where-Object { `$keep -notcontains (`$_.Name -replace '\.dll.*$', '') } |
    Remove-Item -ErrorAction SilentlyContinue
"@
    try {
        $si = New-Object System.Diagnostics.ProcessStartInfo('powershell.exe')
        $si.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand ' +
                        [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($cmd))
        $si.UseShellExecute = $false; $si.CreateNoWindow = $true   # no console window at all
        [void][System.Diagnostics.Process]::Start($si)
    } catch { }
}

# Win32 helpers for docking a console window into a tab page
Import-Type 'dock' -TypeDefinition @'
using System;
using System.Text;
using System.Runtime.InteropServices;

public static class ConsoleDock {
    delegate bool EnumProc(IntPtr hwnd, IntPtr lParam);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr lParam);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr hwnd, StringBuilder sb, int max);
    [DllImport("user32.dll")] static extern IntPtr SetParent(IntPtr child, IntPtr parent);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")] static extern IntPtr GetWindowLongPtr(IntPtr hwnd, int index);
    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW")] static extern IntPtr SetWindowLongPtr(IntPtr hwnd, int index, IntPtr value);
    [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr hwnd, int x, int y, int w, int h, bool repaint);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hwnd, int cmd);
    [DllImport("user32.dll")] public static extern IntPtr SetFocus(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr FindWindow(string cls, string title);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr hwnd);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] static extern bool RedrawWindow(IntPtr hwnd, IntPtr rect, IntPtr rgn, uint flags);

    // Marks the whole window for repainting and returns at once (no RDW_UPDATENOW: a busy console can't stall us).
    public static void Invalidate(IntPtr hwnd) { RedrawWindow(hwnd, IntPtr.Zero, IntPtr.Zero, 0x0001 | 0x0080); }   // RDW_INVALIDATE | RDW_ALLCHILDREN

    // Brings a top-level window with this exact title to the front (restoring it if minimised).
    public static bool Activate(string title) {
        IntPtr h = FindWindow(null, title);
        if (h == IntPtr.Zero) return false;
        if (IsIconic(h)) ShowWindow(h, 9);   // SW_RESTORE
        return SetForegroundWindow(h);
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct PROCESSENTRY32 {
        public uint dwSize, cntUsage, th32ProcessID; public IntPtr th32DefaultHeapID;
        public uint th32ModuleID, cntThreads, th32ParentProcessID; public int pcPriClassBase; public uint dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string szExeFile;
    }
    [DllImport("kernel32.dll")] static extern IntPtr CreateToolhelp32Snapshot(uint flags, uint pid);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern bool Process32FirstW(IntPtr snap, ref PROCESSENTRY32 pe);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern bool Process32NextW(IntPtr snap, ref PROCESSENTRY32 pe);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);

    static System.Collections.Generic.HashSet<uint> SelfAndChildren(uint pid) {
        var set = new System.Collections.Generic.HashSet<uint> { pid };
        IntPtr snap = CreateToolhelp32Snapshot(2, 0);   // TH32CS_SNAPPROCESS
        if (snap == new IntPtr(-1)) return set;
        var pe = new PROCESSENTRY32 { dwSize = (uint)Marshal.SizeOf(typeof(PROCESSENTRY32)) };
        for (bool ok = Process32FirstW(snap, ref pe); ok; ok = Process32NextW(snap, ref pe))
            if (pe.th32ParentProcessID == pid) set.Add(pe.th32ProcessID);
        CloseHandle(snap);
        return set;
    }

    // The console window of a conhost.exe process (may still be hidden).
    // Windows reports a console window as owned by its client process (cmd.exe), so match children too.
    public static IntPtr FindConsoleWindow(int pid) {
        var pids = SelfAndChildren((uint)pid);
        IntPtr found = IntPtr.Zero;
        EnumWindows((h, l) => {
            uint p; GetWindowThreadProcessId(h, out p);
            if (!pids.Contains(p)) return true;
            var sb = new StringBuilder(64);
            GetClassName(h, sb, sb.Capacity);
            if (sb.ToString() == "ConsoleWindowClass") { found = h; return false; }
            return true;
        }, IntPtr.Zero);
        return found;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct STARTUPINFO {
        public int cb; public string lpReserved, lpDesktop, lpTitle;
        public int dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
        public short wShowWindow, cbReserved2; public IntPtr lpReserved2, hStdInput, hStdOutput, hStdError;
    }
    [StructLayout(LayoutKind.Sequential)] struct PROCESS_INFORMATION { public IntPtr hProcess, hThread; public int dwProcessId, dwThreadId; }
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CreateProcess(string app, StringBuilder cmd, IntPtr pa, IntPtr ta, bool inherit, uint flags,
                                     IntPtr env, string dir, ref STARTUPINFO si, out PROCESS_INFORMATION pi);

    // Starts a hidden conhost.exe running 'command'. The console takes its settings (colours, font) from
    // HKCU\Console\<title>, so a title of our own gives the docked consoles a look of their own.
    public static System.Diagnostics.Process StartConsole(string command, string dir, string title) {
        var si = new STARTUPINFO();
        si.cb = Marshal.SizeOf(si); si.lpTitle = title;
        si.dwFlags = 1; si.wShowWindow = 0;   // STARTF_USESHOWWINDOW, SW_HIDE
        string exe = System.IO.Path.Combine(Environment.SystemDirectory, "conhost.exe");
        PROCESS_INFORMATION pi;
        if (!CreateProcess(exe, new StringBuilder("\"" + exe + "\" " + command), IntPtr.Zero, IntPtr.Zero, false, 0,
                           IntPtr.Zero, dir, ref si, out pi))
            throw new System.ComponentModel.Win32Exception();
        try { return System.Diagnostics.Process.GetProcessById(pi.dwProcessId); }   // our handle keeps the id from being reused
        finally { CloseHandle(pi.hThread); CloseHandle(pi.hProcess); }
    }

    [StructLayout(LayoutKind.Sequential)] struct RECT { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr hwnd, out RECT r);
    [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr hwnd, out RECT r);

    // Places a docked console at x,y with a client area of w x h. The window is made wider by its scroll bar
    // so that falls outside the pane and is clipped away (the mouse wheel still scrolls): a light classic
    // scroll bar can't be themed from another process.
    public static void Fit(IntPtr hwnd, int x, int y, int w, int h) {
        w = Math.Max(1, w); h = Math.Max(1, h);
        MoveWindow(hwnd, x, y, Math.Max(1, w - 1), h, false);   // conhost only paints after a real size change
        MoveWindow(hwnd, x, y, w, h, false);
        RECT wr, cr;
        int extra = 0, extraH = 0;
        if (GetWindowRect(hwnd, out wr) && GetClientRect(hwnd, out cr)) {
            extra  = Math.Max(0, Math.Min(64, (wr.Right - wr.Left) - cr.Right));
            extraH = Math.Max(0, Math.Min(64, (wr.Bottom - wr.Top) - cr.Bottom));
        }
        MoveWindow(hwnd, x, y, w + extra, h + extraH, true);
    }

    // Strip the frame, make it a child of 'parent' and show it.
    public static void Embed(IntPtr child, IntPtr parent) {
        const long WS_POPUP = 0x80000000L, WS_CHILD = 0x40000000L, WS_CAPTION = 0x00C00000L,
                   WS_THICKFRAME = 0x00040000L, WS_MINIMIZEBOX = 0x00020000L, WS_MAXIMIZEBOX = 0x00010000L;
        const long WS_EX_APPWINDOW = 0x00040000L;
        long style = GetWindowLongPtr(child, -16).ToInt64();
        style &= ~(WS_POPUP | WS_CAPTION | WS_THICKFRAME | WS_MINIMIZEBOX | WS_MAXIMIZEBOX);
        style |= WS_CHILD;
        SetWindowLongPtr(child, -16, new IntPtr(style));
        long ex = GetWindowLongPtr(child, -20).ToInt64() & ~WS_EX_APPWINDOW;
        SetWindowLongPtr(child, -20, new IntPtr(ex));
        SetParent(child, parent);
        ShowWindow(child, 5);   // SW_SHOW
    }
}
'@

# Carries "open <folder>" from a second launch to the running launcher: one line in, one line back
# ("ok <message>" or "error <message>"). Only this user can connect.
Import-Type 'ipc' -TypeDefinition @'
using System;
using System.IO;
using System.IO.Pipes;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using System.Threading;
using System.Windows.Forms;

public static class OpenPipe {
    static readonly string Name = "AgentTabs-" + Environment.UserName + "-" + System.Diagnostics.Process.GetCurrentProcess().SessionId;

    // Returns the launcher's reply, or null if none answered within timeoutMs.
    public static string Send(string request, int timeoutMs) {
        try {
            using (var pipe = new NamedPipeClientStream(".", Name, PipeDirection.InOut)) {
                pipe.Connect(timeoutMs);
                var w = new StreamWriter(pipe, new UTF8Encoding(false));
                w.WriteLine(request);
                w.Flush();
                return new StreamReader(pipe, Encoding.UTF8).ReadLine();
            }
        } catch (TimeoutException) { return null; }
        catch (IOException) { return null; }
    }

    // Answers requests on a background thread; handler runs on owner's UI thread and returns the reply.
    public static void Serve(Control owner, Func<string, string> handler) {
        var t = new Thread(() => {
            var security = new PipeSecurity();
            security.AddAccessRule(new PipeAccessRule(WindowsIdentity.GetCurrent().User, PipeAccessRights.FullControl, AccessControlType.Allow));
            while (true) {
                try {
                    using (var pipe = new NamedPipeServerStream(Name, PipeDirection.InOut, 1, PipeTransmissionMode.Byte, PipeOptions.None, 0, 0, security)) {
                        pipe.WaitForConnection();
                        string request = new StreamReader(pipe, Encoding.UTF8).ReadLine();
                        string reply;
                        try { reply = (string)owner.Invoke(handler, request); }
                        catch (Exception ex) { reply = "error " + ex.Message; }
                        var w = new StreamWriter(pipe, new UTF8Encoding(false));
                        w.WriteLine(reply);
                        w.Flush();
                        pipe.WaitForPipeDrain();
                    }
                } catch (Exception) { Thread.Sleep(500); }   // e.g. the caller hung up early; listen again
            }
        });
        t.IsBackground = true;
        t.Start();
    }
}
'@

# One launcher per user session: a second start just brings the running one to the front.
$script:Instance = New-Object System.Threading.Mutex($false, 'Local\AgentTabs')
try { $first = $script:Instance.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $first = $true }   # previous one crashed
if ($script:OpenRequest) {
    if ($first) { [Console]::Error.WriteLine('Agent Tabs is not running. Start it first.'); exit 1 }
    $reply = [OpenPipe]::Send("open $script:OpenRequest", 10000)
    if ($null -eq $reply) { [Console]::Error.WriteLine('Agent Tabs is running but did not answer.'); exit 1 }
    if ($reply.StartsWith('ok ')) { $reply.Substring(3); exit 0 }
    [Console]::Error.WriteLine($reply -replace '^error ', ''); exit 1
}
if (-not $first) {
    [void][ConsoleDock]::Activate('Agent Tabs')
    exit 0
}

# Dark theme: palette, native theming calls, owner-drawn tab strip and icon buttons
Import-Type 'ui' -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public static class Palette {
    // IDE "Dark Modern": neutral greys, blue accent, blue status bar
    public static readonly Color Bg           = Color.FromArgb(31, 31, 31);    // editor area, welcome page, dialogs
    public static readonly Color Surface      = Color.FromArgb(24, 24, 24);    // activity bar, side bar, tab bar, pane headers
    public static readonly Color Raised       = Color.FromArgb(49, 49, 49);    // inputs, secondary buttons
    public static readonly Color Hover        = Color.FromArgb(42, 45, 46);    // list row hover
    public static readonly Color Border       = Color.FromArgb(43, 43, 43);
    public static readonly Color InputBorder  = Color.FromArgb(60, 60, 60);
    public static readonly Color Text         = Color.FromArgb(204, 204, 204);
    public static readonly Color TextBright   = Color.FromArgb(240, 240, 240);
    public static readonly Color Muted        = Color.FromArgb(157, 157, 157);
    public static readonly Color Faint        = Color.FromArgb(110, 110, 110);
    public static readonly Color Accent       = Color.FromArgb(0, 120, 212);
    public static readonly Color AccentHover  = Color.FromArgb(2, 110, 193);
    public static readonly Color AccentDown   = Color.FromArgb(0, 95, 170);
    public static readonly Color Link         = Color.FromArgb(77, 170, 252);
    public static readonly Color Running      = Color.FromArgb(137, 209, 133);
    public static readonly Color Selection    = Color.FromArgb(4, 57, 94);
    public static readonly Color SelectionDim = Color.FromArgb(55, 55, 61);
    public static readonly Color ActiveHeader = Color.FromArgb(31, 31, 31);
    public static readonly Color ActiveRim    = Color.FromArgb(0, 120, 212);
    public static readonly Color TabHover     = Color.FromArgb(31, 31, 31);
    public static readonly Color StripBg      = Color.FromArgb(24, 24, 24);
    public static readonly Color StatusBar    = Color.FromArgb(0, 122, 204);
    public static readonly Color Danger       = Color.FromArgb(220, 64, 72);
}

public static class UiNative {
    [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessage(IntPtr hwnd, int msg, IntPtr w, string l);
    [DllImport("user32.dll")] public static extern bool IsChild(IntPtr parent, IntPtr child);

    // Dark title bar (Win10 1809+), caption colour on Windows 11; silently ignored elsewhere.
    public static void DarkTitleBar(IntPtr hwnd, Color caption) {
        int on = 1;
        if (DwmSetWindowAttribute(hwnd, 20, ref on, 4) != 0) DwmSetWindowAttribute(hwnd, 19, ref on, 4);
        int c = ColorTranslator.ToWin32(caption);
        DwmSetWindowAttribute(hwnd, 35, ref c, 4);
    }
    // Frosted (acrylic) title bar on Windows 11; elsewhere falls back to a solid caption colour.
    public static void GlassTitleBar(IntPtr hwnd, Color fallback) {
        int on = 1;
        if (DwmSetWindowAttribute(hwnd, 20, ref on, 4) != 0) DwmSetWindowAttribute(hwnd, 19, ref on, 4);
        int acrylic = 3;   // DWMSBT_TRANSIENTWINDOW
        if (DwmSetWindowAttribute(hwnd, 38, ref acrylic, 4) != 0) {
            int c = ColorTranslator.ToWin32(fallback);
            DwmSetWindowAttribute(hwnd, 35, ref c, 4);
        }
    }

    public static void SetCueBanner(IntPtr hwnd, string text) { SendMessage(hwnd, 0x1501, new IntPtr(1), text); }   // EM_SETCUEBANNER

    [DllImport("uxtheme.dll", CharSet = CharSet.Unicode)] static extern int SetWindowTheme(IntPtr hwnd, string app, string idList);
    // Dark scroll bars (Win10 1809+); ignored where the theme doesn't exist.
    public static void DarkScrollBars(IntPtr hwnd) { try { SetWindowTheme(hwnd, "DarkMode_Explorer", null); } catch (Exception) { } }
}

public class WindowEventArgs : EventArgs {
    public readonly IntPtr Hwnd;
    public WindowEventArgs(IntPtr hwnd) { Hwnd = hwnd; }
}

// Reports mouse clicks on any window inside 'owner'. An embedded console belongs to another process,
// so a click on it never reaches our controls and doesn't move keyboard focus by itself.
public class ClickWatcher : IDisposable {
    delegate IntPtr HookProc(int code, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] static extern IntPtr SetWindowsHookEx(int id, HookProc proc, IntPtr module, uint threadId);
    [DllImport("user32.dll")] static extern bool UnhookWindowsHookEx(IntPtr hook);
    [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr hook, int code, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(POINT pt);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr GetModuleHandle(string name);
    [StructLayout(LayoutKind.Sequential)] struct POINT { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)] struct MSLLHOOKSTRUCT { public POINT pt; public uint mouseData, flags, time; public IntPtr extraInfo; }

    readonly Control owner;
    readonly HookProc proc;   // kept in a field so the GC doesn't collect the callback
    IntPtr hook;
    public event EventHandler<WindowEventArgs> Clicked;

    public ClickWatcher(Control owner) {
        this.owner = owner;
        proc = Callback;
        hook = SetWindowsHookEx(14, proc, GetModuleHandle(null), 0);   // WH_MOUSE_LL
    }

    IntPtr Callback(int code, IntPtr wParam, IntPtr lParam) {
        int msg = wParam.ToInt32();
        if (code >= 0 && (msg == 0x201 || msg == 0x204 || msg == 0x207)) {   // left / right / middle button down
            var info = (MSLLHOOKSTRUCT)Marshal.PtrToStructure(lParam, typeof(MSLLHOOKSTRUCT));
            IntPtr hwnd = WindowFromPoint(info.pt);
            if (hwnd != IntPtr.Zero && Clicked != null && UiNative.IsChild(owner.Handle, hwnd)) {
                // handle it after the hook returns (and after any activation the click causes)
                owner.BeginInvoke(new Action(() => { if (Clicked != null) Clicked(this, new WindowEventArgs(hwnd)); }));
            }
        }
        return CallNextHookEx(hook, code, wParam, lParam);
    }

    public void Dispose() {
        if (hook != IntPtr.Zero) { UnhookWindowsHookEx(hook); hook = IntPtr.Zero; }
    }
}

public class CommandEventArgs : EventArgs {
    public readonly string Name;
    public CommandEventArgs(string name) { Name = name; }
}

// Launcher shortcuts that must work while an embedded console has the keyboard (it would swallow them):
// Ctrl+Tab / Ctrl+PgDn = "next", Ctrl+Shift+Tab / Ctrl+PgUp = "prev", Ctrl+1..9 = "tab:N",
// and, while PaneKeys is set (the current tab is split), Ctrl+Arrow = "pane:left|up|right|down".
// Only active while the launcher is the foreground window; matching keys never reach the console.
public class KeyWatcher : IDisposable {
    delegate IntPtr HookProc(int code, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] static extern IntPtr SetWindowsHookEx(int id, HookProc proc, IntPtr module, uint threadId);
    [DllImport("user32.dll")] static extern bool UnhookWindowsHookEx(IntPtr hook);
    [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr hook, int code, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr hwnd, int flags);
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int vk);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr GetModuleHandle(string name);
    [StructLayout(LayoutKind.Sequential)] struct KBDLLHOOKSTRUCT { public uint vkCode, scanCode, flags, time; public IntPtr extraInfo; }

    readonly Control owner;
    readonly HookProc proc;   // kept in a field so the GC doesn't collect the callback
    readonly HashSet<uint> swallowed = new HashSet<uint>();
    IntPtr hook;
    public event EventHandler<CommandEventArgs> Command;
    public bool PaneKeys;

    public KeyWatcher(Control owner) {
        this.owner = owner;
        proc = Callback;
        hook = SetWindowsHookEx(13, proc, GetModuleHandle(null), 0);   // WH_KEYBOARD_LL
    }

    static bool IsDown(int vk) { return (GetAsyncKeyState(vk) & 0x8000) != 0; }

    string Map(uint vk) {
        bool ctrl = IsDown(0x11), alt = IsDown(0x12), shift = IsDown(0x10);
        if (ctrl && !alt && !shift && PaneKeys) {
            if (vk == 0x25) return "pane:left";
            if (vk == 0x26) return "pane:up";
            if (vk == 0x27) return "pane:right";
            if (vk == 0x28) return "pane:down";
        }
        if (!ctrl || alt) return null;   // needs Ctrl, and not Alt (AltGr is Ctrl+Alt)
        if (vk == 0x09) return shift ? "prev" : "next";   // Tab
        if (vk == 0x21) return "prev";                    // PgUp
        if (vk == 0x22) return "next";                    // PgDn
        if (!shift && vk >= 0x31 && vk <= 0x39) return "tab:" + (vk - 0x30);
        return null;
    }

    IntPtr Callback(int code, IntPtr wParam, IntPtr lParam) {
        if (code >= 0) {
            var k = (KBDLLHOOKSTRUCT)Marshal.PtrToStructure(lParam, typeof(KBDLLHOOKSTRUCT));
            int msg = wParam.ToInt32();
            // with a docked console focused, Windows reports the console itself as the foreground window
            if ((msg == 0x100 || msg == 0x104) && GetAncestor(GetForegroundWindow(), 2) == owner.Handle) {   // key down; 2 = GA_ROOT
                string cmd = Map(k.vkCode);
                if (cmd != null) {
                    swallowed.Add(k.vkCode);
                    owner.BeginInvoke(new Action(() => { if (Command != null) Command(this, new CommandEventArgs(cmd)); }));
                    return new IntPtr(1);
                }
            } else if ((msg == 0x101 || msg == 0x105) && swallowed.Remove(k.vkCode)) {   // matching key up
                return new IntPtr(1);
            }
        }
        return CallNextHookEx(hook, code, wParam, lParam);
    }

    public void Dispose() {
        if (hook != IntPtr.Zero) { UnhookWindowsHookEx(hook); hook = IntPtr.Zero; }
    }
}

public enum Glyph { Close, Add, SplitRight, SplitDown, Chevron, More, Search, Home, Files, Terminal, Gear, Refresh, Folder, Chat }

public static class Glyphs {
    public static GraphicsPath Round(Rectangle r, int radius, bool bottomCorners) {
        var p = new GraphicsPath();
        int d = radius * 2;
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        if (bottomCorners) {
            p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
            p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        } else {
            p.AddLine(r.Right, r.Bottom, r.X, r.Bottom);
        }
        p.CloseFigure();
        return p;
    }

    public static void Draw(Graphics g, Glyph glyph, Rectangle r, Color c) {
        float cx = r.X + r.Width / 2f, cy = r.Y + r.Height / 2f;
        int x = (int)cx, y = (int)cy;
        var old = g.SmoothingMode;
        using (var pen = new Pen(c, 1f)) {
            switch (glyph) {
                case Glyph.Close:
                    g.SmoothingMode = SmoothingMode.AntiAlias;
                    pen.Width = 1.3f;
                    g.DrawLine(pen, cx - 4, cy - 4, cx + 4, cy + 4);
                    g.DrawLine(pen, cx - 4, cy + 4, cx + 4, cy - 4);
                    break;
                case Glyph.Add:
                    g.SmoothingMode = SmoothingMode.None;
                    g.DrawLine(pen, x - 5, y, x + 5, y);
                    g.DrawLine(pen, x, y - 5, x, y + 5);
                    break;
                case Glyph.SplitRight:
                case Glyph.SplitDown:
                    g.SmoothingMode = SmoothingMode.None;
                    var box = new Rectangle(x - 7, y - 6, 14, 12);
                    g.DrawRectangle(pen, box);
                    if (glyph == Glyph.SplitRight) g.DrawLine(pen, box.X + 7, box.Y, box.X + 7, box.Bottom);
                    else g.DrawLine(pen, box.X, box.Y + 6, box.Right, box.Y + 6);
                    break;
                case Glyph.Chevron:
                    g.SmoothingMode = SmoothingMode.AntiAlias;
                    pen.Width = 1.3f;
                    g.DrawLines(pen, new[] { new PointF(cx - 4, cy - 2), new PointF(cx, cy + 2), new PointF(cx + 4, cy - 2) });
                    break;
                case Glyph.More:
                    g.SmoothingMode = SmoothingMode.AntiAlias;
                    using (var b = new SolidBrush(c))
                        for (int i = -1; i <= 1; i++) g.FillEllipse(b, cx + i * 5 - 1.5f, cy - 1.5f, 3, 3);
                    break;
                case Glyph.Search:
                    g.SmoothingMode = SmoothingMode.AntiAlias;
                    pen.Width = 1.4f;
                    g.DrawEllipse(pen, cx - 6, cy - 6, 9, 9);
                    g.DrawLine(pen, cx + 1.5f, cy + 1.5f, cx + 5, cy + 5);
                    break;
                case Glyph.Home:
                    g.SmoothingMode = SmoothingMode.AntiAlias;
                    using (var b = new SolidBrush(c))
                        for (int i = 0; i < 2; i++)
                            for (int j = 0; j < 2; j++)
                                using (var sq = Round(new Rectangle(x - 7 + i * 8, y - 7 + j * 8, 6, 6), 2, true)) g.FillPath(b, sq);
                    break;
                default:
                    DrawIcon(g, glyph, r, c);
                    break;
            }
        }
        g.SmoothingMode = old;
    }

    // Line icons that scale with the box: about 14px in a header button, 24px in the activity bar.
    static void DrawIcon(Graphics g, Glyph glyph, Rectangle r, Color c) {
        float S = Math.Max(8, Math.Min(r.Width, r.Height) - 10);
        float ox = r.X + (r.Width - S) / 2f, oy = r.Y + (r.Height - S) / 2f;
        float cx = ox + S / 2f, cy = oy + S / 2f;
        Func<float, float, PointF> P = (u, v) => new PointF(ox + u * S, oy + v * S);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        using (var pen = new Pen(c, Math.Max(1.2f, S / 13f)))
        using (var b = new SolidBrush(c)) {
            pen.LineJoin = LineJoin.Round; pen.StartCap = LineCap.Round; pen.EndCap = LineCap.Round;
            switch (glyph) {
                case Glyph.Files:   // two pages, the front one with a folded corner
                    g.DrawPolygon(pen, new[] { P(.30f, .20f), P(.66f, .20f), P(.88f, .42f), P(.88f, 1f), P(.30f, 1f) });
                    g.DrawLines(pen, new[] { P(.66f, .20f), P(.66f, .42f), P(.88f, .42f) });
                    g.DrawLines(pen, new[] { P(.12f, .82f), P(.12f, 0f), P(.56f, 0f) });
                    break;
                case Glyph.Terminal:   // window with a prompt
                    using (var path = Round(Rectangle.Round(new RectangleF(ox, oy + S * .08f, S, S * .84f)), (int)Math.Max(2, S / 8), true))
                        g.DrawPath(pen, path);
                    g.DrawLines(pen, new[] { P(.20f, .36f), P(.38f, .52f), P(.20f, .68f) });
                    g.DrawLine(pen, P(.46f, .68f), P(.74f, .68f));
                    break;
                case Glyph.Gear:
                    using (var tp = new Pen(c, S / 7f))
                        for (int k = 0; k < 8; k++) {
                            double a = k * Math.PI / 4;
                            float ca = (float)Math.Cos(a), sa = (float)Math.Sin(a);
                            g.DrawLine(tp, cx + ca * S * .30f, cy + sa * S * .30f, cx + ca * S * .48f, cy + sa * S * .48f);
                        }
                    g.DrawEllipse(pen, cx - S * .32f, cy - S * .32f, S * .64f, S * .64f);
                    g.DrawEllipse(pen, cx - S * .12f, cy - S * .12f, S * .24f, S * .24f);
                    break;
                case Glyph.Refresh: {   // clockwise arc with an arrowhead at its upper-right end
                    float R = S * .4f;
                    g.DrawArc(pen, cx - R, cy - R, 2 * R, 2 * R, 30, 300);
                    double th = 330 * Math.PI / 180;
                    var p = new PointF(cx + (float)Math.Cos(th) * R, cy + (float)Math.Sin(th) * R);
                    float dx = (float)-Math.Sin(th), dy = (float)Math.Cos(th), nx = -dy, ny = dx, h = S * .17f;
                    g.FillPolygon(b, new[] { new PointF(p.X + dx * h, p.Y + dy * h), new PointF(p.X + nx * h, p.Y + ny * h), new PointF(p.X - nx * h, p.Y - ny * h) });
                    break;
                }
                case Glyph.Folder:
                    g.DrawPolygon(pen, new[] { P(0f, .14f), P(.38f, .14f), P(.50f, .28f), P(1f, .28f), P(1f, .88f), P(0f, .88f) });
                    break;
                case Glyph.Chat:   // speech bubble with a tail at the lower left
                    using (var path = Round(Rectangle.Round(new RectangleF(ox, oy + S * .06f, S, S * .66f)), (int)Math.Max(2, S / 5), true))
                        g.DrawPath(pen, path);
                    g.DrawLines(pen, new[] { P(.24f, .72f), P(.20f, .96f), P(.48f, .72f) });
                    break;
            }
        }
    }

    // Project badges: a rounded square in a colour picked from the name, with the name's first letter.
    static readonly Color[] AvatarColors = {
        Color.FromArgb(217, 119, 87), Color.FromArgb(94, 129, 244), Color.FromArgb(76, 175, 130), Color.FromArgb(171, 104, 214),
        Color.FromArgb(222, 168, 62), Color.FromArgb(56, 178, 172), Color.FromArgb(229, 102, 120), Color.FromArgb(121, 134, 203)
    };

    public static Color AvatarColor(string name) {
        int h = 0;
        foreach (char ch in (name ?? "").ToLowerInvariant()) h = unchecked(h * 31 + ch);
        return AvatarColors[(h & 0x7fffffff) % AvatarColors.Length];
    }

    // 'ring' outlines the badge in the background colour so overlapping badges stay separate.
    public static void DrawAvatar(Graphics g, string name, Rectangle r, Color ring, bool dim) {
        var oldMode = g.SmoothingMode;
        var oldHint = g.TextRenderingHint;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.AntiAliasGridFit;
        Color c = AvatarColor(name);
        if (dim) c = Color.FromArgb(150, c);
        using (var path = Round(r, Math.Max(3, r.Width / 4), true)) {
            using (var b = new SolidBrush(c)) g.FillPath(b, path);
            if (ring.A > 0) using (var p = new Pen(ring, 2f)) g.DrawPath(p, path);
        }
        string letter = "?";
        foreach (char ch in name ?? "") if (char.IsLetterOrDigit(ch)) { letter = char.ToUpperInvariant(ch).ToString(); break; }
        using (var f = new Font("Segoe UI Semibold", r.Height * 0.52f, FontStyle.Regular, GraphicsUnit.Pixel))
        using (var sf = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center })
        using (var tb = new SolidBrush(Color.FromArgb(dim ? 190 : 255, Color.White)))
            g.DrawString(letter, f, tb, new RectangleF(r.X, r.Y + 0.5f, r.Width, r.Height), sf);
        g.SmoothingMode = oldMode;
        g.TextRenderingHint = oldHint;
    }

    public static Bitmap Avatar(string name, int s) {
        var bmp = new Bitmap(s, s);
        using (var g = Graphics.FromImage(bmp)) DrawAvatar(g, name, new Rectangle(0, 0, s - 1, s - 1), Color.Transparent, false);
        return bmp;
    }

    // App icon: accent rounded square with a white terminal prompt.
    public static Bitmap AppIcon(int s) {
        var bmp = new Bitmap(s, s);
        using (var g = Graphics.FromImage(bmp)) {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            using (var path = Round(new Rectangle(0, 0, s - 1, s - 1), Math.Max(2, s / 4), true))
            using (var b = new SolidBrush(Palette.Accent))
                g.FillPath(b, path);
            using (var pen = new Pen(Color.White, Math.Max(1.5f, s / 9f))) {
                pen.StartCap = LineCap.Round; pen.EndCap = LineCap.Round; pen.LineJoin = LineJoin.Round;
                g.DrawLines(pen, new[] { new PointF(s * .28f, s * .32f), new PointF(s * .48f, s * .5f), new PointF(s * .28f, s * .68f) });
                g.DrawLine(pen, s * .56f, s * .68f, s * .74f, s * .68f);
            }
        }
        return bmp;
    }
}

// Rounded flat button (primary = accent fill) that works as a dialog's Accept/Cancel button.
public class UiButton : Control, IButtonControl {
    bool hot, down;
    public bool Primary { get; set; }
    public DialogResult DialogResult { get; set; }

    public UiButton() {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer |
                 ControlStyles.ResizeRedraw | ControlStyles.SupportsTransparentBackColor, true);
        BackColor = Color.Transparent;
        Cursor = Cursors.Hand;
        Height = 28;
    }

    public void NotifyDefault(bool value) { }
    public void PerformClick() { if (Enabled) OnClick(EventArgs.Empty); }

    protected override void OnClick(EventArgs e) {
        hot = false; down = false; Invalidate();   // a dialog opened from the click may swallow MouseLeave
        var f = FindForm();
        if (f != null && DialogResult != DialogResult.None) f.DialogResult = DialogResult;
        base.OnClick(e);
    }
    protected override void OnMouseEnter(EventArgs e) { hot = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { hot = false; down = false; Invalidate(); base.OnMouseLeave(e); }
    protected override void OnMouseDown(MouseEventArgs e) { if (e.Button == MouseButtons.Left) { down = true; Invalidate(); } base.OnMouseDown(e); }
    protected override void OnMouseUp(MouseEventArgs e) { down = false; Invalidate(); base.OnMouseUp(e); }
    protected override void OnKeyUp(KeyEventArgs e) { if (e.KeyCode == Keys.Space) PerformClick(); base.OnKeyUp(e); }
    protected override void OnGotFocus(EventArgs e) { Invalidate(); base.OnGotFocus(e); }
    protected override void OnLostFocus(EventArgs e) { Invalidate(); base.OnLostFocus(e); }
    protected override void OnEnabledChanged(EventArgs e) { Invalidate(); base.OnEnabledChanged(e); }
    protected override void OnTextChanged(EventArgs e) { Invalidate(); base.OnTextChanged(e); }

    protected override void OnPaint(PaintEventArgs e) {
        var g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        var r = new Rectangle(0, 0, Width - 1, Height - 1);
        // flat IDE buttons: accent fill for the primary one, grey for the rest
        Color fill, border, text;
        if (!Enabled) { fill = Palette.Raised; border = Color.FromArgb(18, Color.White); text = Palette.Faint; }
        else if (Primary) { fill = down ? Palette.AccentDown : hot ? Palette.AccentHover : Palette.Accent; border = Color.FromArgb(18, Color.White); text = Color.White; }
        else { fill = down ? Palette.Hover : hot ? Palette.InputBorder : Palette.Raised; border = Color.FromArgb(18, Color.White); text = Palette.Text; }
        if (Focused && ShowFocusCues && Enabled) border = Primary ? Color.White : Palette.Accent;
        using (var path = Glyphs.Round(r, 3, true)) {
            using (var b = new SolidBrush(fill)) g.FillPath(b, path);
            using (var p = new Pen(border)) g.DrawPath(p, path);
        }
        TextRenderer.DrawText(g, Text, Font, ClientRectangle, text,
            TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine | TextFormatFlags.NoPrefix);
    }
}

// On/off switch with a label; same Checked / CheckedChanged API as a CheckBox.
public class ToggleSwitch : Control {
    bool isChecked, hot;
    public event EventHandler CheckedChanged;

    public bool Checked {
        get { return isChecked; }
        set {
            if (value == isChecked) return;
            isChecked = value;
            Invalidate();
            if (CheckedChanged != null) CheckedChanged(this, EventArgs.Empty);
        }
    }

    public ToggleSwitch() {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer |
                 ControlStyles.ResizeRedraw | ControlStyles.SupportsTransparentBackColor, true);
        BackColor = Color.Transparent;
        ForeColor = Palette.Text;
        Cursor = Cursors.Hand;
        Height = 22;
    }

    void FitWidth() { Width = 30 + TextRenderer.MeasureText(Text, Font).Width; }
    protected override void OnTextChanged(EventArgs e) { FitWidth(); Invalidate(); base.OnTextChanged(e); }
    protected override void OnFontChanged(EventArgs e) { FitWidth(); base.OnFontChanged(e); }
    protected override void OnClick(EventArgs e) { Checked = !Checked; base.OnClick(e); }
    protected override void OnKeyUp(KeyEventArgs e) { if (e.KeyCode == Keys.Space) Checked = !Checked; base.OnKeyUp(e); }
    protected override void OnMouseEnter(EventArgs e) { hot = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { hot = false; Invalidate(); base.OnMouseLeave(e); }
    protected override void OnGotFocus(EventArgs e) { Invalidate(); base.OnGotFocus(e); }
    protected override void OnLostFocus(EventArgs e) { Invalidate(); base.OnLostFocus(e); }

    protected override void OnPaint(PaintEventArgs e) {
        // drawn as an IDE settings checkbox: a small square box with a tick
        var g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        var box = new Rectangle(0, (Height - 18) / 2, 17, 17);
        Color fill = isChecked ? (hot ? Palette.AccentHover : Palette.Accent) : Palette.Raised;
        Color edge = Focused && ShowFocusCues ? Palette.Accent : isChecked ? fill : hot ? Palette.Muted : Palette.InputBorder;
        using (var path = Glyphs.Round(box, 3, true)) {
            using (var b = new SolidBrush(fill)) g.FillPath(b, path);
            using (var p = new Pen(edge)) g.DrawPath(p, path);
        }
        if (isChecked)
            using (var p = new Pen(Color.White, 1.7f)) {
                p.StartCap = LineCap.Round; p.EndCap = LineCap.Round; p.LineJoin = LineJoin.Round;
                g.DrawLines(p, new[] { new PointF(box.X + 4, box.Y + 9), new PointF(box.X + 7.5f, box.Y + 12.5f), new PointF(box.X + 13.5f, box.Y + 5) });
            }
        var tr = new Rectangle(28, 0, Width - 28, Height);
        TextRenderer.DrawText(g, Text, Font, tr, ForeColor,
            TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine | TextFormatFlags.NoPrefix);
    }
}

// Small flat icon button (close / split) used in pane headers.
public class GlyphButton : Control {
    Glyph glyph;
    bool hot;
    public bool Danger { get; set; }
    public Glyph Glyph { get { return glyph; } set { glyph = value; Invalidate(); } }

    public GlyphButton() {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer |
                 ControlStyles.ResizeRedraw | ControlStyles.SupportsTransparentBackColor, true);
        SetStyle(ControlStyles.Selectable, false);
        BackColor = Color.Transparent;
        Size = new Size(28, 24);
        Cursor = Cursors.Hand;
    }

    protected override void OnMouseEnter(EventArgs e) { hot = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { hot = false; Invalidate(); base.OnMouseLeave(e); }
    protected override void OnClick(EventArgs e) { hot = false; Invalidate(); base.OnClick(e); }   // a dialog may swallow MouseLeave

    protected override void OnPaint(PaintEventArgs e) {
        if (hot && Enabled) {
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            using (var path = Glyphs.Round(new Rectangle(0, 0, Width - 1, Height - 1), 4, true))
            using (var b = new SolidBrush(Danger ? Palette.Danger : Color.FromArgb(36, Color.White)))
                e.Graphics.FillPath(b, path);
        }
        Color c = !Enabled ? Palette.Faint : hot ? (Danger ? Color.White : Palette.Text) : Palette.Muted;
        Glyphs.Draw(e.Graphics, glyph, ClientRectangle, c);
    }
}

// Activity bar button: a large line icon; the selected one is bright with an accent bar on its left
// edge. Badge > 0 shows a count in a small accent circle (e.g. open sessions).
public class ActivityButton : Control {
    Glyph glyph;
    bool selected, hot;
    int badge;
    public Glyph Glyph { get { return glyph; } set { glyph = value; Invalidate(); } }
    public bool Selected { get { return selected; } set { selected = value; Invalidate(); } }
    public int Badge { get { return badge; } set { badge = value; Invalidate(); } }

    public ActivityButton() {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer |
                 ControlStyles.ResizeRedraw, true);
        SetStyle(ControlStyles.Selectable, false);
        BackColor = Palette.Surface;
        Size = new Size(48, 48);
        Cursor = Cursors.Hand;
    }

    protected override void OnMouseEnter(EventArgs e) { hot = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { hot = false; Invalidate(); base.OnMouseLeave(e); }

    protected override void OnPaint(PaintEventArgs e) {
        var g = e.Graphics;
        g.Clear(BackColor);
        if (selected) using (var b = new SolidBrush(Palette.Accent)) g.FillRectangle(b, 0, 0, 2, Height);
        Glyphs.Draw(g, glyph, new Rectangle((Width - 34) / 2, (Height - 34) / 2, 34, 34), selected || hot ? Palette.TextBright : Palette.Muted);
        if (badge > 0) {
            string s = badge > 99 ? "99+" : badge.ToString();
            using (var f = new Font("Segoe UI Semibold", 7f)) {
                int w = Math.Max(16, TextRenderer.MeasureText(s, f).Width + 2);
                var r = new Rectangle(Width - w - 6, Height - 22, w, 16);
                g.SmoothingMode = SmoothingMode.AntiAlias;
                using (var path = Glyphs.Round(r, 7, true)) using (var b = new SolidBrush(Palette.Accent)) g.FillPath(b, path);
                TextRenderer.DrawText(g, s, f, r, Color.White,
                    TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine | TextFormatFlags.NoPadding);
            }
        }
    }
}

// Pane title: project name plus its folder on one shared text baseline (two Labels in
// different fonts, each centred on its own, don't line up). Long folders shorten in the middle.
public class PaneTitle : Control {
    string subtitle = "";
    public Font SubFont { get; set; }
    public string Subtitle { get { return subtitle; } set { subtitle = value ?? ""; Invalidate(); } }

    public PaneTitle() {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer |
                 ControlStyles.ResizeRedraw | ControlStyles.SupportsTransparentBackColor, true);
        SetStyle(ControlStyles.Selectable, false);
        BackColor = Color.Transparent;
    }

    protected override void OnTextChanged(EventArgs e) { Invalidate(); base.OnTextChanged(e); }

    static float Ascent(Font f, float dpi) {
        var ff = f.FontFamily;
        return f.SizeInPoints * dpi / 72f * ff.GetCellAscent(f.Style) / ff.GetEmHeight(f.Style);
    }

    protected override void OnPaint(PaintEventArgs e) {
        var g = e.Graphics;
        Font nf = Font, sf = SubFont ?? Font;
        float dpi = g.DpiY, na = Ascent(nf, dpi), sa = Ascent(sf, dpi);
        float baseline = (Height - nf.GetHeight(dpi)) / 2f + na;   // centre the name; the folder sits on its baseline
        const TextFormatFlags flags = TextFormatFlags.NoPadding | TextFormatFlags.SingleLine | TextFormatFlags.NoPrefix;
        TextRenderer.DrawText(g, Text, nf, new Point(0, (int)Math.Round(baseline - na)), ForeColor, flags);
        int x = TextRenderer.MeasureText(g, Text, nf, Size.Empty, flags).Width + 10;
        if (subtitle.Length > 0 && x < Width - 8) {
            var r = new Rectangle(x, (int)Math.Round(baseline - sa), Width - x - 6, (int)Math.Ceiling(sf.GetHeight(dpi)) + 2);
            TextRenderer.DrawText(g, subtitle, sf, r, Palette.Muted, flags | TextFormatFlags.PathEllipsis);
        }
    }
}

public class StripTab {
    public string Text = "";
    public string ToolTip = "";
    public bool Closable = true;
    public bool Home;            // draw the grid icon instead of project badges
    public string[] Avatars;     // project names of the tab's panes, one badge each (up to 3)
    public object Tag;
}

public class StripTabEventArgs : EventArgs {
    public readonly int Index;
    public readonly Point Location;
    public StripTabEventArgs(int index, Point location) { Index = index; Location = location; }
}

// Tab strip, IDE style: flat rectangular tabs with project badges; the selected tab takes the editor's
// colour with an accent line along its top. Close button on the selected / hovered tab, "+" after the
// last tab and an "all tabs" list button at the right end; the mouse wheel steps through tabs.
public class TabStripControl : Control {
    public readonly List<StripTab> Tabs = new List<StripTab>();
    public event EventHandler<StripTabEventArgs> TabSelected;
    public event EventHandler<StripTabEventArgs> TabCloseRequested;
    public event EventHandler<StripTabEventArgs> TabContextMenu;
    public event EventHandler<StripTabEventArgs> ListClicked;   // Location = bottom-right of the button
    public event EventHandler AddClicked;

    const int MinTab = 72, MaxTab = 240, Badge = 16, BadgeStep = 10;
    const TextFormatFlags TextFlags = TextFormatFlags.Left | TextFormatFlags.VerticalCenter |
        TextFormatFlags.EndEllipsis | TextFormatFlags.SingleLine | TextFormatFlags.NoPrefix;
    int selected = -1, hover = -1;
    bool hoverClose, hoverAdd, hoverList;
    Rectangle addRect, listRect;
    readonly ToolTip tip = new ToolTip();
    string tipText;

    public TabStripControl() {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                 ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        SetStyle(ControlStyles.Selectable, false);
        BackColor = Palette.StripBg;
        Height = 35;
    }

    public int SelectedIndex {
        get { return selected; }
        set { selected = value; Invalidate(); }
    }

    static int BadgeWidth(StripTab t) {
        if (t.Home) return Badge;
        int n = t.Avatars == null ? 0 : Math.Min(3, t.Avatars.Length);
        return n == 0 ? 0 : Badge + (n - 1) * BadgeStep;
    }

    Rectangle[] LayoutTabs() {
        int tabH = Height - 1, btnY = (Height - 24) / 2;
        listRect = new Rectangle(Width - 34, btnY, 26, 24);
        int n = Tabs.Count, avail = Width - 40 - 36, total = 0;
        var widths = new int[n];
        for (int i = 0; i < n; i++) {
            int bw = BadgeWidth(Tabs[i]);
            int w = TextRenderer.MeasureText(Tabs[i].Text ?? "", Font).Width + 24 + (bw > 0 ? bw + 8 : 0) + (Tabs[i].Closable ? 24 : 0);
            widths[i] = Math.Max(90, Math.Min(MaxTab, w));
            total += widths[i];
        }
        if (n > 0 && total > avail) {
            int each = Math.Max(MinTab, avail / n);
            for (int i = 0; i < n; i++) widths[i] = Math.Min(widths[i], each);
        }
        var rects = new Rectangle[n];
        int x = 0;
        for (int i = 0; i < n; i++) {
            rects[i] = new Rectangle(x, 0, widths[i], tabH);
            x += widths[i];
        }
        addRect = new Rectangle(x + 5, btnY, 26, 24);
        return rects;
    }

    static Rectangle CloseRect(Rectangle t) { return new Rectangle(t.Right - 27, t.Y + (t.Height - 20) / 2, 20, 20); }

    static void FillRound(Graphics g, Rectangle r, int radius, Color c) {
        g.SmoothingMode = SmoothingMode.AntiAlias;
        using (var path = Glyphs.Round(r, radius, true)) using (var b = new SolidBrush(c)) g.FillPath(b, path);
        g.SmoothingMode = SmoothingMode.None;
    }

    static int HitTab(Rectangle[] rects, Point p) {
        for (int i = 0; i < rects.Length; i++) if (rects[i].Contains(p)) return i;
        return -1;
    }

    bool OnClose(Rectangle[] rects, int i, Point p) { return i >= 0 && Tabs[i].Closable && CloseRect(rects[i]).Contains(p); }

    protected override void OnPaint(PaintEventArgs e) {
        var g = e.Graphics;
        g.Clear(Palette.StripBg);
        var rects = LayoutTabs();
        using (var border = new Pen(Palette.Border)) {
            g.DrawLine(border, 0, Height - 1, Width, Height - 1);   // under the inactive tabs; the selected one covers it

            for (int i = 0; i < rects.Length; i++) {
                var t = Tabs[i];
                var rc = rects[i];
                bool sel = i == selected, hot = i == hover;
                Color bg = sel ? Palette.Bg : hot ? Palette.TabHover : Palette.StripBg;
                using (var b = new SolidBrush(bg)) g.FillRectangle(b, rc.X, 0, rc.Width, sel ? Height : rc.Height);
                g.DrawLine(border, rc.Right - 1, 0, rc.Right - 1, Height - 1);
                if (sel) using (var b = new SolidBrush(Palette.Accent)) g.FillRectangle(b, rc.X, 0, rc.Width - 1, 1);

                int x = rc.X + 12, cy = rc.Y + rc.Height / 2;
                int bw = BadgeWidth(t);
                if (t.Home) {
                    Glyphs.Draw(g, Glyph.Home, new Rectangle(x, cy - Badge / 2, Badge, Badge), sel ? Palette.Link : Palette.Muted);
                } else if (bw > 0) {
                    int n = Math.Min(3, t.Avatars.Length);
                    for (int k = n - 1; k >= 0; k--)   // first badge on top
                        Glyphs.DrawAvatar(g, t.Avatars[k], new Rectangle(x + k * BadgeStep, cy - Badge / 2, Badge, Badge), bg, !sel && !hot);
                }
                if (bw > 0) x += bw + 8;

                var tr = new Rectangle(x, rc.Y, rc.Right - x - (t.Closable ? 30 : 12), rc.Height);
                TextRenderer.DrawText(g, t.Text, Font, tr, sel ? Palette.TextBright : hot ? Palette.Text : Palette.Muted, TextFlags);
                if (t.Closable && (sel || hot)) {
                    var cr = CloseRect(rc);
                    bool hc = hot && hoverClose;
                    if (hc) FillRound(g, cr, 4, Color.FromArgb(36, Color.White));
                    Glyphs.Draw(g, Glyph.Close, cr, hc || sel ? Palette.Text : Palette.Muted);
                }
            }
        }

        if (hoverAdd) FillRound(g, addRect, 4, Color.FromArgb(30, Color.White));
        Glyphs.Draw(g, Glyph.Add, addRect, hoverAdd ? Palette.TextBright : Palette.Muted);
        if (hoverList) FillRound(g, listRect, 4, Color.FromArgb(30, Color.White));
        Glyphs.Draw(g, Glyph.Chevron, listRect, hoverList ? Palette.TextBright : Palette.Muted);
    }

    static string Shortcut(int i, int count) {
        if (i < 8) return "Ctrl+" + (i + 1);
        return i == count - 1 ? "Ctrl+9" : "";
    }

    protected override void OnMouseMove(MouseEventArgs e) {
        var rects = LayoutTabs();
        int h = HitTab(rects, e.Location);
        bool hc = OnClose(rects, h, e.Location);
        bool ha = h < 0 && addRect.Contains(e.Location);
        bool hl = h < 0 && listRect.Contains(e.Location);
        if (h != hover || hc != hoverClose || ha != hoverAdd || hl != hoverList) {
            hover = h; hoverClose = hc; hoverAdd = ha; hoverList = hl;
            Invalidate();
        }
        string want = null;
        if (h >= 0) {
            string key = Shortcut(h, Tabs.Count);
            want = hc ? "Close tab" : Tabs[h].ToolTip + (key == "" ? "" : "\n" + key);
        } else if (ha) want = "Open a project in a new tab";
        else if (hl) want = "All tabs (Ctrl+Tab / Ctrl+Shift+Tab to cycle)";
        if (want != tipText) { tipText = want; tip.SetToolTip(this, want ?? ""); }
        base.OnMouseMove(e);
    }

    protected override void OnMouseWheel(MouseEventArgs e) {
        base.OnMouseWheel(e);
        int next = Math.Max(0, Math.Min(Tabs.Count - 1, selected + (e.Delta < 0 ? 1 : -1)));
        if (next != selected && TabSelected != null) TabSelected(this, new StripTabEventArgs(next, e.Location));
    }

    protected override void OnMouseLeave(EventArgs e) {
        hover = -1; hoverClose = false; hoverAdd = false; hoverList = false; tipText = null;
        tip.SetToolTip(this, "");
        Invalidate();
        base.OnMouseLeave(e);
    }

    protected override void OnMouseDown(MouseEventArgs e) {
        base.OnMouseDown(e);
        if (e.Button != MouseButtons.Left) return;
        var rects = LayoutTabs();
        int h = HitTab(rects, e.Location);
        if (h >= 0 && !OnClose(rects, h, e.Location) && TabSelected != null) TabSelected(this, new StripTabEventArgs(h, e.Location));
    }

    protected override void OnMouseUp(MouseEventArgs e) {
        base.OnMouseUp(e);
        var rects = LayoutTabs();
        int h = HitTab(rects, e.Location);
        var args = new StripTabEventArgs(h, e.Location);
        if (e.Button == MouseButtons.Left) {
            if (OnClose(rects, h, e.Location)) { if (TabCloseRequested != null) TabCloseRequested(this, args); }
            else if (h < 0 && addRect.Contains(e.Location)) {
                hoverAdd = false; Invalidate();
                if (AddClicked != null) AddClicked(this, EventArgs.Empty);
            } else if (h < 0 && listRect.Contains(e.Location)) {
                hoverList = false; Invalidate();
                if (ListClicked != null) ListClicked(this, new StripTabEventArgs(-1, new Point(listRect.Right, listRect.Bottom)));
            }
        } else if (e.Button == MouseButtons.Middle) {
            if (h >= 0 && Tabs[h].Closable && TabCloseRequested != null) TabCloseRequested(this, args);
        } else if (e.Button == MouseButtons.Right) {
            if (h >= 0 && TabContextMenu != null) TabContextMenu(this, args);
        }
    }
}

public class DarkMenuColors : ProfessionalColorTable {
    public override Color ToolStripDropDownBackground { get { return Palette.Bg; } }
    public override Color MenuBorder { get { return Color.FromArgb(69, 69, 69); } }
    public override Color MenuItemBorder { get { return Palette.Accent; } }
    public override Color MenuItemSelected { get { return Palette.Accent; } }
    public override Color MenuItemSelectedGradientBegin { get { return Palette.Accent; } }
    public override Color MenuItemSelectedGradientEnd { get { return Palette.Accent; } }
    public override Color ImageMarginGradientBegin { get { return Palette.Bg; } }
    public override Color ImageMarginGradientMiddle { get { return Palette.Bg; } }
    public override Color ImageMarginGradientEnd { get { return Palette.Bg; } }
    public override Color SeparatorDark { get { return Palette.InputBorder; } }
    public override Color SeparatorLight { get { return Palette.Bg; } }

    public static ToolStripRenderer CreateRenderer() {
        return new ToolStripProfessionalRenderer(new DarkMenuColors()) { RoundedEdges = false };
    }
}
'@

# Chat view: the Claude-app style alternative to a docked console. It runs "claude -p" with stream-json in and out,
# shows the conversation as formatted messages and answers permission prompts with buttons.
Import-Type 'chat' -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;

// Chat view: a Claude-app style conversation driven by "claude -p" in stream-json mode.
// C# 5 only (Windows PowerShell compiles this with the .NET Framework compiler).

public static class ChatNative {
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, string lParam);
    // Grey placeholder text in a single-line TextBox.
    public static void CueBanner(TextBox box, string text) {
        if (box.IsHandleCreated) SendMessage(box.Handle, 0x1501, (IntPtr)1, text);
        else box.HandleCreated += (s, e) => SendMessage(box.Handle, 0x1501, (IntPtr)1, text);
    }
}

public static class ChatColors {
    public static readonly Color Bg           = Color.FromArgb(31, 31, 31);
    public static readonly Color Text         = Color.FromArgb(222, 222, 218);
    public static readonly Color Bright       = Color.FromArgb(244, 244, 240);
    public static readonly Color Muted        = Color.FromArgb(158, 158, 152);
    public static readonly Color Faint        = Color.FromArgb(118, 118, 113);
    public static readonly Color Bubble       = Color.FromArgb(46, 46, 44);
    public static readonly Color Box          = Color.FromArgb(39, 39, 38);
    public static readonly Color BoxBorder    = Color.FromArgb(62, 62, 60);
    public static readonly Color BoxBorderLit = Color.FromArgb(92, 92, 88);
    public static readonly Color CodeBg       = Color.FromArgb(24, 24, 23);
    public static readonly Color CodeText     = Color.FromArgb(214, 214, 208);
    public static readonly Color InlineCodeBg = Color.FromArgb(52, 52, 50);
    public static readonly Color Link         = Color.FromArgb(122, 172, 255);
    public static readonly Color Accent       = Color.FromArgb(217, 119, 87);    // Claude orange
    public static readonly Color AccentHot    = Color.FromArgb(230, 136, 105);
    public static readonly Color Danger       = Color.FromArgb(235, 110, 105);
    public static readonly Color Hover        = Color.FromArgb(52, 52, 50);
}

public static class ChatFonts {
    public static readonly Font Body  = new Font("Segoe UI", 10.5f);
    public static readonly Font Small = new Font("Segoe UI", 9f);
    public static readonly Font Bold  = new Font("Segoe UI Semibold", 10.5f);
    public static readonly string MonoFace = Installed("Cascadia Mono") ? "Cascadia Mono" : "Consolas";
    static bool Installed(string face) {
        try { using (var f = new Font(face, 10f)) return string.Equals(f.Name, face, StringComparison.OrdinalIgnoreCase); }
        catch (Exception) { return false; }
    }
}

public static class ChatDraw {
    public static GraphicsPath Round(RectangleF r, float radius) {
        var p = new GraphicsPath();
        float d = Math.Min(radius * 2, Math.Min(r.Width, r.Height));
        if (d < 1) { p.AddRectangle(r); return p; }
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }
    public static void Box(Graphics g, RectangleF r, float radius, Color fill, Color border) {
        g.SmoothingMode = SmoothingMode.AntiAlias;
        using (var path = Round(r, radius)) {
            if (fill.A > 0) using (var b = new SolidBrush(fill)) g.FillPath(b, path);
            if (border.A > 0) using (var p = new Pen(border)) g.DrawPath(p, path);
        }
    }
    public static void Chevron(Graphics g, float x, float cy, bool down, Color c) {
        g.SmoothingMode = SmoothingMode.AntiAlias;
        using (var p = new Pen(c, 1.4f)) {
            p.StartCap = LineCap.Round; p.EndCap = LineCap.Round; p.LineJoin = LineJoin.Round;
            if (down) g.DrawLines(p, new[] { new PointF(x, cy - 2), new PointF(x + 4, cy + 2), new PointF(x + 8, cy - 2) });
            else g.DrawLines(p, new[] { new PointF(x + 2, cy - 4), new PointF(x + 6, cy), new PointF(x + 2, cy + 4) });
        }
    }
}

// ------------------------------------------------------------------ JSON
public static class J {
    public static object Parse(string s) { int i = 0; object v = Value(s, ref i); return v; }

    static void Ws(string s, ref int i) { while (i < s.Length && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n')) i++; }

    static object Value(string s, ref int i) {
        Ws(s, ref i);
        if (i >= s.Length) throw new FormatException("Unexpected end");
        char c = s[i];
        if (c == '{') {
            var d = new Dictionary<string, object>();
            i++; Ws(s, ref i);
            if (s[i] == '}') { i++; return d; }
            while (true) {
                Ws(s, ref i);
                string k = Str(s, ref i);
                Ws(s, ref i);
                if (s[i] != ':') throw new FormatException("Expected :");
                i++;
                d[k] = Value(s, ref i);
                Ws(s, ref i);
                if (s[i] == ',') { i++; continue; }
                if (s[i] == '}') { i++; return d; }
                throw new FormatException("Expected }");
            }
        }
        if (c == '[') {
            var l = new List<object>();
            i++; Ws(s, ref i);
            if (s[i] == ']') { i++; return l; }
            while (true) {
                l.Add(Value(s, ref i));
                Ws(s, ref i);
                if (s[i] == ',') { i++; continue; }
                if (s[i] == ']') { i++; return l; }
                throw new FormatException("Expected ]");
            }
        }
        if (c == '"') return Str(s, ref i);
        if (string.CompareOrdinal(s, i, "true", 0, 4) == 0) { i += 4; return true; }
        if (string.CompareOrdinal(s, i, "false", 0, 5) == 0) { i += 5; return false; }
        if (string.CompareOrdinal(s, i, "null", 0, 4) == 0) { i += 4; return null; }
        int st = i;
        while (i < s.Length && "+-0123456789.eE".IndexOf(s[i]) >= 0) i++;
        if (st == i) throw new FormatException("Bad value");
        return double.Parse(s.Substring(st, i - st), CultureInfo.InvariantCulture);
    }

    static string Str(string s, ref int i) {
        if (s[i] != '"') throw new FormatException("Expected string");
        i++;
        var sb = new StringBuilder();
        while (true) {
            char c = s[i++];
            if (c == '"') break;
            if (c != '\\') { sb.Append(c); continue; }
            char e = s[i++];
            switch (e) {
                case 'n': sb.Append('\n'); break;
                case 't': sb.Append('\t'); break;
                case 'r': sb.Append('\r'); break;
                case 'b': sb.Append('\b'); break;
                case 'f': sb.Append('\f'); break;
                case 'u': sb.Append((char)Convert.ToInt32(s.Substring(i, 4), 16)); i += 4; break;
                default: sb.Append(e); break;
            }
        }
        return sb.ToString();
    }

    public static object Get(object o, string key) {
        var d = o as Dictionary<string, object>;
        object v;
        return d != null && d.TryGetValue(key, out v) ? v : null;
    }
    public static string S(object o, string key) { return Get(o, key) as string; }
    public static bool B(object o, string key) { object v = Get(o, key); return v is bool && (bool)v; }
    public static Dictionary<string, object> D(object o, string key) { return Get(o, key) as Dictionary<string, object>; }
    public static List<object> L(object o, string key) { return Get(o, key) as List<object>; }

    public static Dictionary<string, object> Obj(params object[] kv) {
        var d = new Dictionary<string, object>();
        for (int i = 0; i + 1 < kv.Length; i += 2) d[(string)kv[i]] = kv[i + 1];
        return d;
    }

    public static string Write(object v) { var sb = new StringBuilder(); W(sb, v); return sb.ToString(); }

    static void W(StringBuilder sb, object v) {
        if (v == null) sb.Append("null");
        else if (v is string) Q(sb, (string)v);
        else if (v is bool) sb.Append((bool)v ? "true" : "false");
        else if (v is double) sb.Append(((double)v).ToString("R", CultureInfo.InvariantCulture));
        else if (v is int || v is long) sb.Append(Convert.ToString(v, CultureInfo.InvariantCulture));
        else if (v is Dictionary<string, object>) {
            sb.Append('{');
            bool first = true;
            foreach (var kv in (Dictionary<string, object>)v) {
                if (!first) sb.Append(',');
                first = false;
                Q(sb, kv.Key); sb.Append(':'); W(sb, kv.Value);
            }
            sb.Append('}');
        } else if (v is System.Collections.IList) {
            sb.Append('[');
            bool first = true;
            foreach (object x in (System.Collections.IList)v) {
                if (!first) sb.Append(',');
                first = false;
                W(sb, x);
            }
            sb.Append(']');
        } else Q(sb, v.ToString());
    }

    static void Q(StringBuilder sb, string s) {
        sb.Append('"');
        foreach (char c in s) {
            switch (c) {
                case '"': sb.Append("\\\""); break;
                case '\\': sb.Append("\\\\"); break;
                case '\n': sb.Append("\\n"); break;
                case '\r': sb.Append("\\r"); break;
                case '\t': sb.Append("\\t"); break;
                default:
                    if (c < 0x20) sb.Append("\\u").Append(((int)c).ToString("x4")); else sb.Append(c);
                    break;
            }
        }
        sb.Append('"');
    }
}

// ------------------------------------------------------------------ the claude process
public class ClaudeMessageEventArgs : EventArgs {
    public readonly Dictionary<string, object> Data;
    public ClaudeMessageEventArgs(Dictionary<string, object> data) { Data = data; }
}

// Runs claude with piped stdio. Output lines are parsed on a background thread and raised on the UI thread.
public class ClaudeProcess {
    static Control marshal;   // created on the UI thread; its BeginInvoke brings events back there
    Process proc;
    StreamWriter input;
    readonly StringBuilder errors = new StringBuilder();
    public event EventHandler<ClaudeMessageEventArgs> Message;
    public event EventHandler Exited;
    public int ExitCode;

    public static void Init() {
        if (marshal == null) { marshal = new Control(); marshal.CreateControl(); }
    }

    public bool Running { get { try { return proc != null && !proc.HasExited; } catch (Exception) { return false; } } }
    public string ErrorText { get { lock (errors) return errors.ToString(); } }

    public static string FindClaude() {
        var dirs = new List<string>((Environment.GetEnvironmentVariable("PATH") ?? "").Split(';'));
        dirs.Add(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".local\\bin"));
        foreach (string raw in dirs) {
            string d = raw.Trim().Trim('"');
            if (d.Length == 0) continue;
            foreach (string ext in new[] { ".exe", ".cmd", ".bat" }) {
                try {
                    string f = Path.Combine(d, "claude" + ext);
                    if (File.Exists(f)) return f;
                } catch (Exception) { }
            }
        }
        return null;
    }

    public void Start(string args, string dir) {
        Init();
        string exe = FindClaude();
        if (exe == null) throw new FileNotFoundException("Claude Code (claude) wasn't found on your PATH.");
        var si = new ProcessStartInfo();
        if (exe.EndsWith(".exe", StringComparison.OrdinalIgnoreCase)) { si.FileName = exe; si.Arguments = args; }
        else {
            si.FileName = Environment.GetEnvironmentVariable("ComSpec") ?? "cmd.exe";
            si.Arguments = "/d /s /c \"\"" + exe + "\" " + args + "\"";
        }
        si.WorkingDirectory = dir;
        si.UseShellExecute = false; si.CreateNoWindow = true;
        si.RedirectStandardInput = true; si.RedirectStandardOutput = true; si.RedirectStandardError = true;
        si.StandardOutputEncoding = new UTF8Encoding(false);
        si.StandardErrorEncoding = new UTF8Encoding(false);
        lock (errors) errors.Length = 0;
        var p = Process.Start(si);
        proc = p;
        input = new StreamWriter(p.StandardInput.BaseStream, new UTF8Encoding(false));
        input.NewLine = "\n";
        input.AutoFlush = true;

        var outThread = new Thread(() => {
            try {
                string line;
                while ((line = p.StandardOutput.ReadLine()) != null) {
                    if (line.Length == 0 || line[0] != '{') continue;
                    Dictionary<string, object> m;
                    try { m = J.Parse(line) as Dictionary<string, object>; } catch (Exception) { continue; }
                    if (m == null) continue;
                    Post(p, () => { if (Message != null) Message(this, new ClaudeMessageEventArgs(m)); });
                }
            } catch (Exception) { }
            try { p.WaitForExit(); } catch (Exception) { }
            Post(p, () => {
                try { ExitCode = p.ExitCode; } catch (Exception) { }
                if (Exited != null) Exited(this, EventArgs.Empty);
            });
        });
        outThread.IsBackground = true;
        outThread.Start();

        var errThread = new Thread(() => {
            try {
                string l;
                while ((l = p.StandardError.ReadLine()) != null)
                    lock (errors) {
                        errors.AppendLine(l);
                        if (errors.Length > 8000) errors.Remove(0, errors.Length - 8000);
                    }
            } catch (Exception) { }
        });
        errThread.IsBackground = true;
        errThread.Start();
    }

    // Events of a process that was since replaced or killed are dropped.
    void Post(Process p, Action a) {
        try { marshal.BeginInvoke(new Action(() => { if (p == proc) a(); })); } catch (Exception) { }
    }

    public bool Send(string json) {
        try {
            if (!Running) return false;
            input.WriteLine(json);
            return true;
        } catch (Exception) { return false; }
    }

    public void CloseInput() { try { if (input != null) input.Close(); } catch (Exception) { } }

    public bool WaitForExit(int ms) {
        var p = proc;
        if (p == null) return true;
        try { return p.WaitForExit(ms); } catch (Exception) { return true; }
    }

    public void Kill() {
        var p = proc;
        proc = null;
        if (p == null) return;
        try { if (!p.HasExited) KillTree(p.Id); } catch (Exception) { }
    }

    public static void KillTree(int pid) {
        try {
            var k = new ProcessStartInfo("taskkill.exe", "/T /F /PID " + pid);
            k.UseShellExecute = false; k.CreateNoWindow = true;
            using (var t = Process.Start(k)) t.WaitForExit(3000);
        } catch (Exception) { }
    }
}

// ------------------------------------------------------------------ markdown -> RTF
public enum SegKind { Text, Code, Table }
public class MdSegment { public SegKind Kind; public string Text; public string Lang; }

public static class Md {
    public const int BodyFs = 21;   // half-points: 10.5 pt
    public const int LineSpacing = 336;   // \sl in 240ths of a line: 1.4 lines
    static readonly Regex LinkRx   = new Regex(@"\G\[([^\]\n]+)\]\(([^)\s]+)\)");
    static readonly Regex HeadRx   = new Regex(@"^(#{1,6})\s+(.*)$");
    static readonly Regex BulletRx = new Regex(@"^[-*+]\s+(?:\[([ xX])\]\s+)?(.*)$");
    static readonly Regex NumRx    = new Regex(@"^(\d{1,3})[.)]\s+(.*)$");
    static readonly Regex RuleRx   = new Regex(@"^(?:-{3,}|\*{3,}|_{3,})$");
    static readonly Regex TableRuleRx = new Regex(@"^\|?[\s:\-|]+\|?$");

    // Splits markdown into prose, fenced code and tables.
    public static List<MdSegment> Split(string md) {
        var segs = new List<MdSegment>();
        string[] lines = (md ?? "").Replace("\r\n", "\n").Replace('\r', '\n').Split('\n');
        var buf = new StringBuilder();
        Action flush = () => {
            if (buf.ToString().Trim().Length > 0) segs.Add(new MdSegment { Kind = SegKind.Text, Text = buf.ToString() });
            buf.Length = 0;
        };
        for (int i = 0; i < lines.Length; i++) {
            string l = lines[i], t = l.TrimStart();
            if (t.StartsWith("```") || t.StartsWith("~~~")) {
                flush();
                string fence = t.Substring(0, 3);
                string lang = t.Substring(3).Trim();
                int indent = l.Length - t.Length;
                var code = new StringBuilder();
                for (i++; i < lines.Length; i++) {
                    if (lines[i].TrimStart().StartsWith(fence)) break;
                    string cl = lines[i];
                    int k = 0;
                    while (k < indent && k < cl.Length && cl[k] == ' ') k++;
                    code.Append(cl.Substring(k)).Append('\n');
                }
                segs.Add(new MdSegment { Kind = SegKind.Code, Text = code.ToString().TrimEnd('\n'), Lang = lang });
                continue;
            }
            if (t.StartsWith("|") && i + 1 < lines.Length && lines[i + 1].Contains("-") && TableRuleRx.IsMatch(lines[i + 1].Trim())) {
                flush();
                var tb = new StringBuilder();
                for (; i < lines.Length && lines[i].TrimStart().StartsWith("|"); i++) tb.Append(lines[i]).Append('\n');
                i--;
                segs.Add(new MdSegment { Kind = SegKind.Table, Text = tb.ToString() });
                continue;
            }
            buf.Append(l).Append('\n');
        }
        flush();
        return segs;
    }

    static string C(Color c) { return "\\red" + c.R + "\\green" + c.G + "\\blue" + c.B + ";"; }

    // Colour table: 1 text, 2 muted, 3 code, 4 inline code background, 5 link, 6 bright, 7 danger
    public static string Header() {
        return "{\\rtf1\\ansi\\ansicpg1252\\deff0\\uc1{\\fonttbl{\\f0\\fswiss Segoe UI;}{\\f1\\fmodern " + ChatFonts.MonoFace +
               ";}{\\f2\\fswiss Segoe UI Semibold;}}{\\colortbl ;" + C(ChatColors.Text) + C(ChatColors.Muted) + C(ChatColors.CodeText) +
               C(ChatColors.InlineCodeBg) + C(ChatColors.Link) + C(ChatColors.Bright) + C(ChatColors.Danger) + "}\\viewkind4\\uc1 ";
    }

    public static void Esc(StringBuilder r, string s) {
        if (s == null) return;
        foreach (char c in s) {
            if (c == '\\' || c == '{' || c == '}') r.Append('\\').Append(c);
            else if (c == '\n') r.Append("\\line ");
            else if (c == '\t') r.Append("\\tab ");
            else if (c < 0x20) { }
            else if (c > 127) r.Append("\\u").Append((int)(short)c).Append('?');
            else r.Append(c);
        }
    }

    public static string StripMarks(string s) {
        s = Regex.Replace(s, @"\[([^\]]+)\]\([^)]*\)", "$1");
        return s.Replace("**", "").Replace("__", "").Replace("`", "");
    }

    class Para { public char Kind; public int Level; public string Marker; public string Text; }

    static List<Para> Parse(string md) {
        var paras = new List<Para>();
        Para cur = null;
        foreach (string raw in md.Replace("\r", "").Split('\n')) {
            string l = raw.TrimEnd();
            string t = l.TrimStart();
            int ind = l.Length - t.Length;
            if (t.Length == 0) { cur = null; continue; }
            Match m;
            if ((m = HeadRx.Match(t)).Success) {
                paras.Add(new Para { Kind = 'h', Level = m.Groups[1].Length, Text = m.Groups[2].Value.TrimEnd('#', ' ') });
                cur = null; continue;
            }
            if (RuleRx.IsMatch(t)) { paras.Add(new Para { Kind = 'r' }); cur = null; continue; }
            if ((m = BulletRx.Match(t)).Success) {
                string marker = m.Groups[1].Success ? (m.Groups[1].Value == " " ? "\u2610" : "\u2611") : "\u2022";
                cur = new Para { Kind = 'l', Level = Math.Min(3, ind / 2), Marker = marker, Text = m.Groups[2].Value };
                paras.Add(cur); continue;
            }
            if ((m = NumRx.Match(t)).Success) {
                cur = new Para { Kind = 'l', Level = Math.Min(3, ind / 2), Marker = m.Groups[1].Value + ".", Text = m.Groups[2].Value };
                paras.Add(cur); continue;
            }
            if (t.StartsWith(">")) {
                string q = t.TrimStart('>').Trim();
                if (cur != null && cur.Kind == 'q') cur.Text += " " + q;
                else { cur = new Para { Kind = 'q', Text = q }; paras.Add(cur); }
                continue;
            }
            if (cur != null && (cur.Kind == 'p' || cur.Kind == 'l')) { cur.Text += " " + t; continue; }   // a wrapped line
            cur = new Para { Kind = 'p', Text = t };
            paras.Add(cur);
        }
        return paras;
    }

    public static string TextRtf(string md, List<KeyValuePair<string, string>> links) {
        var paras = Parse(md ?? "");
        var r = new StringBuilder(Header());
        int fs = BodyFs;
        for (int i = 0; i < paras.Count; i++) {
            Para p = paras[i];
            bool last = i == paras.Count - 1;
            // the gap goes above a paragraph (\\sb), not below: an inline-code highlight would fill a gap below the line
            Para prev = i == 0 ? null : paras[i - 1];
            int sb = prev == null ? 0 : (prev.Kind == 'l' && p.Kind == 'l') ? 80 : p.Kind == 'h' ? 280 : prev.Kind == 'h' ? 100 : 220;
            r.Append("\\pard\\sl").Append(LineSpacing).Append("\\slmult1\\sa0\\sb").Append(sb).Append(' ');
            switch (p.Kind) {
                case 'h': {
                    int size = p.Level == 1 ? fs + 9 : p.Level == 2 ? fs + 5 : fs + 1;
                    r.Append("\\f2\\fs").Append(size).Append("\\cf6 ");
                    Inline(r, p.Text, links, size);
                    r.Append("\\f0 ");
                    break;
                }
                case 'l': {
                    int li = 380 + p.Level * 360;
                    int fi = p.Marker.Length > 2 ? 340 : 260;
                    r.Append("\\li").Append(li).Append("\\fi-").Append(fi).Append("\\tx").Append(li).Append("\\f0\\fs").Append(fs).Append("\\cf2 ");
                    Esc(r, p.Marker);
                    r.Append("\\cf1\\tab ");
                    Inline(r, p.Text, links, fs);
                    break;
                }
                case 'q':
                    r.Append("\\li320\\f0\\fs").Append(fs).Append("\\cf2\\i ");
                    Inline(r, p.Text, links, fs);
                    r.Append("\\i0 ");
                    break;
                case 'r':
                    r.Append("\\fs6 ");
                    break;
                default:
                    r.Append("\\f0\\fs").Append(fs).Append("\\cf1 ");
                    Inline(r, p.Text, links, fs);
                    break;
            }
            if (!last) r.Append("\\par\r\n");
        }
        r.Append('}');
        return r.ToString();
    }

    static void Inline(StringBuilder r, string s, List<KeyValuePair<string, string>> links, int fs) {
        bool bold = false, ital = false, strike = false;
        int i = 0, n = s.Length;
        while (i < n) {
            char c = s[i];
            if (c == '\\' && i + 1 < n && "\\`*_{}[]()#+-.!|~<>".IndexOf(s[i + 1]) >= 0) { Esc(r, s[i + 1].ToString()); i += 2; continue; }
            if (c == '`') {
                int k = 1;
                while (i + k < n && s[i + k] == '`') k++;
                int end = s.IndexOf(new string('`', k), i + k, StringComparison.Ordinal);
                if (end > 0) {
                    string code = s.Substring(i + k, end - i - k);
                    if (k > 1) code = code.Trim();
                    r.Append("{\\f1\\fs").Append(fs - 2).Append("\\highlight4\\cf3 ");
                    Esc(r, code);
                    r.Append('}');
                    i = end + k; continue;
                }
            }
            if ((c == '*' || c == '_') && i + 1 < n && s[i + 1] == c) {
                string mark = new string(c, 2);
                if (bold || (i + 2 < n && s[i + 2] != ' ' && s.IndexOf(mark, i + 2, StringComparison.Ordinal) > 0)) {
                    bold = !bold;
                    r.Append(bold ? "\\b " : "\\b0 ");
                    i += 2; continue;
                }
            }
            if (c == '*' || c == '_') {
                bool prevWord = i > 0 && char.IsLetterOrDigit(s[i - 1]);
                bool nextWord = i + 1 < n && char.IsLetterOrDigit(s[i + 1]);
                if (ital) {
                    if (i > 0 && s[i - 1] != ' ' && (c == '*' || !nextWord)) { ital = false; r.Append("\\i0 "); i++; continue; }
                } else if (i + 1 < n && s[i + 1] != ' ' && (c == '*' || !prevWord) && s.IndexOf(c, i + 1) > 0) {
                    ital = true; r.Append("\\i "); i++; continue;
                }
            }
            if (c == '~' && i + 1 < n && s[i + 1] == '~') {
                strike = !strike;
                r.Append(strike ? "\\strike " : "\\strike0 ");
                i += 2; continue;
            }
            if (c == '[') {
                Match m = LinkRx.Match(s, i);
                if (m.Success) {
                    string text = StripMarks(m.Groups[1].Value);
                    if (links != null) links.Add(new KeyValuePair<string, string>(text, m.Groups[2].Value));
                    r.Append("{\\cf5\\ul ");
                    Esc(r, text);
                    r.Append('}');
                    i += m.Length; continue;
                }
            }
            Esc(r, c.ToString());
            i++;
        }
        if (bold) r.Append("\\b0 ");
        if (ital) r.Append("\\i0 ");
        if (strike) r.Append("\\strike0 ");
    }

    public static string PlainRtf(string text, int color, int fs) {
        var r = new StringBuilder(Header());
        r.Append("\\pard\\sl").Append(LineSpacing).Append("\\slmult1\\f0\\fs").Append(fs).Append("\\cf").Append(color).Append(' ');
        Esc(r, (text ?? "").Replace("\r\n", "\n").TrimEnd('\n'));
        r.Append('}');
        return r.ToString();
    }

    public static string CodeRtf(string code) {
        var r = new StringBuilder(Header());
        r.Append("\\pard\\sl280\\slmult1\\f1\\fs19\\cf3 ");
        Esc(r, code);
        r.Append('}');
        return r.ToString();
    }

    public static string TableRtf(string table) {
        var rows = new List<string[]>();
        int cols = 0;
        foreach (string raw in table.Split('\n')) {
            string t = raw.Trim();
            if (t.Length == 0 || TableRuleRx.IsMatch(t)) continue;
            if (t.StartsWith("|")) t = t.Substring(1);
            if (t.EndsWith("|")) t = t.Substring(0, t.Length - 1);
            string[] cells = t.Split('|');
            for (int k = 0; k < cells.Length; k++) cells[k] = StripMarks(cells[k].Trim());
            rows.Add(cells);
            cols = Math.Max(cols, cells.Length);
        }
        var widths = new int[cols];
        foreach (var row in rows)
            for (int k = 0; k < row.Length; k++) widths[k] = Math.Min(48, Math.Max(widths[k], row[k].Length));
        var r = new StringBuilder(Header());
        r.Append("\\pard\\sl280\\slmult1\\f1\\fs19\\cf1 ");
        int total = 0;
        foreach (int w in widths) total += w + 3;
        for (int k = 0; k < rows.Count; k++) {
            var line = new StringBuilder();
            for (int c = 0; c < cols; c++) {
                string cell = c < rows[k].Length ? rows[k][c] : "";
                line.Append(cell.PadRight(widths[c]));
                if (c < cols - 1) line.Append("   ");
            }
            if (k == 0) r.Append("\\b ");
            Esc(r, line.ToString().TrimEnd());
            if (k == 0) {
                r.Append("\\b0\\line\\cf2 ");
                Esc(r, new string('\u2500', Math.Max(3, total - 3)));
                r.Append("\\cf1 ");
            }
            if (k < rows.Count - 1) r.Append("\\line ");
        }
        r.Append('}');
        return r.ToString();
    }
}

// ------------------------------------------------------------------ controls
// Read-only rich text that sizes itself to its content and passes the mouse wheel to the chat's scroller.
public class ChatText : RichTextBox {
    [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr h, int msg, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern bool HideCaret(IntPtr h);
    class LinkRange { public int Start, Length; public string Url; }
    readonly List<LinkRange> ranges = new List<LinkRange>();
    static ContextMenuStrip menu;
    public int ContentHeight;
    public event EventHandler ContentHeightChanged;

    public ChatText() {
        BorderStyle = BorderStyle.None;
        ReadOnly = true;
        ScrollBars = RichTextBoxScrollBars.None;
        WordWrap = true;
        DetectUrls = true;
        TabStop = false;
        BackColor = ChatColors.Bg;
        ForeColor = ChatColors.Text;
        Height = 20;
        ContentsResized += (s, e) => {
            int h = e.NewRectangle.Height;
            if (h == ContentHeight) return;
            ContentHeight = h;
            Height = h + 2;
            if (ContentHeightChanged != null) ContentHeightChanged(this, EventArgs.Empty);
        };
        LinkClicked += (s, e) => OpenUrl(e.LinkText);
        ContextMenuStrip = SharedMenu();
    }

    public void SetContent(string rtf, List<KeyValuePair<string, string>> links) {
        Rtf = rtf;
        ranges.Clear();
        if (links != null && links.Count > 0) {
            string txt = Text;
            int from = 0;
            foreach (var l in links) {
                int at = txt.IndexOf(l.Key, from, StringComparison.Ordinal);
                if (at < 0) continue;
                ranges.Add(new LinkRange { Start = at, Length = l.Key.Length, Url = l.Value });
                from = at + l.Key.Length;
            }
        }
        RequestResize();
    }

    public void RequestResize() { if (IsHandleCreated) SendMessage(Handle, 0x0419, IntPtr.Zero, IntPtr.Zero); }   // EM_REQUESTRESIZE

    public void Fit(int width) {
        width = Math.Max(20, width);
        if (Width != width) Width = width;
        RequestResize();
    }

    protected override void OnHandleCreated(EventArgs e) {
        base.OnHandleCreated(e);
        RequestResize();
    }

    static void OpenUrl(string url) {
        if (url == null) return;
        if (url.StartsWith("http://", StringComparison.OrdinalIgnoreCase) || url.StartsWith("https://", StringComparison.OrdinalIgnoreCase)) {
            try { Process.Start(url); } catch (Exception) { }
        }
    }

    string LinkAt(Point p) {
        if (ranges.Count == 0) return null;
        int i = GetCharIndexFromPosition(p);
        Point cp = GetPositionFromCharIndex(i);
        if (p.Y < cp.Y - 2 || p.Y > cp.Y + Font.Height * 2 || p.X < cp.X - 2 || p.X > cp.X + 24) return null;
        foreach (var r in ranges) if (i >= r.Start && i < r.Start + r.Length) return r.Url;
        return null;
    }

    protected override void OnMouseMove(MouseEventArgs e) {
        base.OnMouseMove(e);
        if (ranges.Count > 0) Cursor = LinkAt(e.Location) != null ? Cursors.Hand : Cursors.IBeam;
    }

    protected override void OnMouseUp(MouseEventArgs e) {
        base.OnMouseUp(e);
        HideCaret(Handle);
        if (e.Button == MouseButtons.Left && SelectionLength == 0) OpenUrl(LinkAt(e.Location));
    }

    protected override void OnSelectionChanged(EventArgs e) { base.OnSelectionChanged(e); if (IsHandleCreated) HideCaret(Handle); }

    protected override void WndProc(ref Message m) {
        if (m.Msg == 0x020A) {   // WM_MOUSEWHEEL: scroll the conversation, not this box
            Control c = Parent;
            while (c != null && !(c is ChatScroller)) c = c.Parent;
            if (c != null) { SendMessage(c.Handle, m.Msg, m.WParam, m.LParam); return; }
        }
        base.WndProc(ref m);
        if (m.Msg == 0x0007) HideCaret(Handle);   // WM_SETFOCUS
    }

    static ContextMenuStrip SharedMenu() {
        if (menu != null) return menu;
        menu = new ContextMenuStrip();
        menu.ShowImageMargin = false;
        var copy = new ToolStripMenuItem("Copy");
        copy.ShortcutKeyDisplayString = "Ctrl+C";
        copy.ForeColor = ChatColors.Text;
        copy.Click += (s, e) => { var t = menu.SourceControl as ChatText; if (t != null) t.Copy(); };
        var all = new ToolStripMenuItem("Select all");
        all.ForeColor = ChatColors.Text;
        all.Click += (s, e) => { var t = menu.SourceControl as ChatText; if (t != null) { t.Focus(); t.SelectAll(); } };
        menu.Items.Add(copy);
        menu.Items.Add(all);
        menu.Opening += (s, e) => { var t = menu.SourceControl as ChatText; copy.Enabled = t != null && t.SelectionLength > 0; };
        return menu;
    }
}

public class ChatScroller : Panel {
    [DllImport("uxtheme.dll", CharSet = CharSet.Unicode)] static extern int SetWindowTheme(IntPtr h, string app, string id);
    public event EventHandler UserScrolled;
    public ChatScroller() { AutoScroll = true; DoubleBuffered = true; }
    protected override void OnHandleCreated(EventArgs e) {
        base.OnHandleCreated(e);
        try { SetWindowTheme(Handle, "DarkMode_Explorer", null); } catch (Exception) { }
    }
    protected override void OnMouseWheel(MouseEventArgs e) {
        base.OnMouseWheel(e);
        if (UserScrolled != null) UserScrolled(this, EventArgs.Empty);
    }
    protected override void OnScroll(ScrollEventArgs se) {
        base.OnScroll(se);
        if (UserScrolled != null) UserScrolled(this, EventArgs.Empty);
    }
    protected override Point ScrollToControl(Control activeControl) { return DisplayRectangle.Location; }   // don't jump when a message is clicked
}

public abstract class ChatBlock : Panel {
    public event EventHandler HeightChanged;
    public int TopGap = 18;
    protected ChatBlock() {
        BackColor = ChatColors.Bg;
        SetStyle(ControlStyles.OptimizedDoubleBuffer | ControlStyles.AllPaintingInWmPaint | ControlStyles.ResizeRedraw | ControlStyles.UserPaint, true);
    }
    protected void Changed() { if (HeightChanged != null) HeightChanged(this, EventArgs.Empty); }
    // Lays the block out for this width and returns its height.
    public abstract int Arrange(int width);
    protected ChatText NewText(Color bg) {
        var t = new ChatText();
        t.BackColor = bg;
        t.ContentHeightChanged += (s, e) => Changed();
        Controls.Add(t);
        return t;
    }
}

public class MdTextBlock : ChatBlock {
    readonly ChatText text;
    string src;
    public MdTextBlock() { text = NewText(ChatColors.Bg); }
    public void SetText(string md) {
        if (md == src) return;
        src = md;
        var links = new List<KeyValuePair<string, string>>();
        text.SetContent(Md.TextRtf(md, links), links);
    }
    public override int Arrange(int width) {
        text.Location = Point.Empty;
        text.Fit(width);
        return text.Height;
    }
}

// Fenced code (or a table): a dark rounded box with the language and a Copy button above the code.
public class CodeBlock : ChatBlock {
    readonly ChatText text;
    string code = "", lang = "";
    bool hotCopy, copied;
    Rectangle copyRect;
    public CodeBlock() {
        text = NewText(ChatColors.CodeBg);
        TopGap = 14;
    }
    public void SetCode(string code, string lang, bool table) {
        if (code == this.code && lang == this.lang) return;
        this.code = code ?? ""; this.lang = table ? "table" : (lang ?? "");
        text.SetContent(table ? Md.TableRtf(code) : Md.CodeRtf(code), null);
        Invalidate();
    }
    public override int Arrange(int width) {
        text.Location = new Point(16, 34);
        text.Fit(width - 32);
        return 34 + text.Height + 12;
    }
    protected override void OnPaint(PaintEventArgs e) {
        var g = e.Graphics;
        g.Clear(ChatColors.Bg);
        ChatDraw.Box(g, new RectangleF(0.5f, 0.5f, Width - 1.5f, Height - 1.5f), 10, ChatColors.CodeBg, ChatColors.BoxBorder);
        TextRenderer.DrawText(g, lang.Length > 0 ? lang : "code", ChatFonts.Small, new Point(14, 9), ChatColors.Faint, TextFormatFlags.NoPrefix);
        string label = copied ? "Copied" : "Copy";
        Size sz = TextRenderer.MeasureText(label, ChatFonts.Small);
        copyRect = new Rectangle(Width - sz.Width - 22, 5, sz.Width + 12, 22);
        if (hotCopy) ChatDraw.Box(g, copyRect, 5, ChatColors.Hover, Color.Empty);
        TextRenderer.DrawText(g, label, ChatFonts.Small, copyRect, hotCopy ? ChatColors.Text : ChatColors.Faint,
            TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix);
    }
    protected override void OnMouseMove(MouseEventArgs e) {
        base.OnMouseMove(e);
        bool h = copyRect.Contains(e.Location);
        if (h != hotCopy) { hotCopy = h; Cursor = h ? Cursors.Hand : Cursors.Default; Invalidate(); }
    }
    protected override void OnMouseLeave(EventArgs e) { base.OnMouseLeave(e); hotCopy = false; copied = false; Invalidate(); }
    protected override void OnMouseUp(MouseEventArgs e) {
        base.OnMouseUp(e);
        if (e.Button == MouseButtons.Left && copyRect.Contains(e.Location)) {
            try { Clipboard.SetText(code.Length > 0 ? code : " "); copied = true; } catch (Exception) { }
            Invalidate();
        }
    }
}

// One assistant text block, split into prose and code parts. Updated in place while it streams in.
public class AssistantBlock : ChatBlock {
    readonly List<ChatBlock> parts = new List<ChatBlock>();
    string src;
    public void SetMarkdown(string md) {
        if (md == src) return;
        src = md;
        var segs = Md.Split(md);
        SuspendLayout();
        for (int i = 0; i < segs.Count; i++) {
            MdSegment s = segs[i];
            bool wantText = s.Kind == SegKind.Text;
            if (i < parts.Count && (parts[i] is MdTextBlock) != wantText) {
                while (parts.Count > i) { var x = parts[parts.Count - 1]; parts.RemoveAt(parts.Count - 1); x.Dispose(); }
            }
            if (i >= parts.Count) {
                ChatBlock b = wantText ? (ChatBlock)new MdTextBlock() : new CodeBlock();
                b.HeightChanged += (o, e) => Changed();
                parts.Add(b);
                Controls.Add(b);
            }
            if (wantText) ((MdTextBlock)parts[i]).SetText(s.Text);
            else ((CodeBlock)parts[i]).SetCode(s.Text, s.Lang, s.Kind == SegKind.Table);
        }
        while (parts.Count > segs.Count) { var x = parts[parts.Count - 1]; parts.RemoveAt(parts.Count - 1); x.Dispose(); }
        ResumeLayout(false);
        Changed();
    }
    public override int Arrange(int width) {
        int y = 0;
        for (int i = 0; i < parts.Count; i++) {
            if (i > 0) y += parts[i].TopGap - 4;
            int h = parts[i].Arrange(width);
            parts[i].SetBounds(0, y, width, h);
            y += h;
        }
        return y;
    }
}

// The user's message: a rounded bubble on the right.
public class UserBlock : ChatBlock {
    readonly ChatText text;
    readonly string raw;
    readonly List<ChatImage> images;
    readonly List<Rectangle> tiles = new List<Rectangle>();
    Rectangle bubble;
    const int ImgH = 110, Gap = 6;
    public UserBlock(string message) : this(message, null) { }
    public UserBlock(string message, List<ChatImage> images) {
        raw = (message ?? "").Replace("\r\n", "\n").TrimEnd('\n');
        this.images = images ?? new List<ChatImage>();
        text = NewText(ChatColors.Bubble);
        text.SetContent(Md.PlainRtf(raw, 6, Md.BodyFs), null);
        text.Visible = raw.Length > 0 || this.images.Count == 0;
        TopGap = 26;
    }
    // Images first, in rows aligned to the right; returns the height they take.
    int ArrangeImages(int width) {
        tiles.Clear();
        if (images.Count == 0) return 0;
        int max = Math.Max(60, (int)(width * 0.82));
        var rows = new List<List<Size>>();
        var row = new List<Size>();
        int rw = 0;
        foreach (var im in images) {
            Size s = im.SizeAt(ImgH);
            if (s.Width > max) s.Width = max;
            if (row.Count > 0 && rw + Gap + s.Width > max) { rows.Add(row); row = new List<Size>(); rw = 0; }
            rw += (row.Count > 0 ? Gap : 0) + s.Width;
            row.Add(s);
        }
        rows.Add(row);
        int y = 0;
        foreach (var r in rows) {
            int total = 0;
            foreach (var s in r) total += s.Width;
            total += Gap * (r.Count - 1);
            int x = width - total;
            foreach (var s in r) { tiles.Add(new Rectangle(x, y, s.Width, ImgH)); x += s.Width + Gap; }
            y += ImgH + Gap;
        }
        return y - Gap;
    }
    public override int Arrange(int width) {
        int top = ArrangeImages(width);
        if (!text.Visible) { bubble = Rectangle.Empty; Invalidate(); return top + 1; }
        if (top > 0) top += 8;
        int max = Math.Max(60, (int)(width * 0.82) - 36);
        Size need = TextRenderer.MeasureText(raw.Length == 0 ? " " : raw, ChatFonts.Body, new Size(max, int.MaxValue),
            TextFormatFlags.WordBreak | TextFormatFlags.NoPrefix | TextFormatFlags.TextBoxControl);
        int tw = Math.Min(max, need.Width + 8);
        int bw = tw + 36;
        text.Location = new Point(width - bw + 18, top + 11);
        text.Fit(tw);
        bubble = new Rectangle(width - bw, top, bw, text.Height + 22);
        Invalidate();
        return bubble.Bottom + 1;
    }
    protected override void OnPaint(PaintEventArgs e) {
        e.Graphics.Clear(ChatColors.Bg);
        for (int i = 0; i < tiles.Count && i < images.Count; i++) images[i].Draw(e.Graphics, tiles[i]);
        if (!bubble.IsEmpty) ChatDraw.Box(e.Graphics, bubble, 16, ChatColors.Bubble, Color.Empty);
    }
    protected override void Dispose(bool disposing) {
        if (disposing) foreach (var im in images) im.Dispose();
        base.Dispose(disposing);
    }
}

public class ToolEntry {
    public string Id, Name, Result;
    public Dictionary<string, object> Input;
    public bool Done, Error;
}

public static class ToolText {
    public static string Pretty(string name) {
        if (name != null && name.StartsWith("mcp__")) {
            string[] p = name.Split(new[] { "__" }, StringSplitOptions.None);
            if (p.Length >= 3) return p[1].Replace('_', ' ') + ": " + p[2];
        }
        return name ?? "tool";
    }

    static string Lines(string s, int max, int width) {
        if (string.IsNullOrEmpty(s)) return "";
        string[] l = s.Replace("\r\n", "\n").TrimEnd('\n').Split('\n');
        var sb = new StringBuilder();
        for (int i = 0; i < l.Length && i < max; i++) {
            if (i > 0) sb.Append('\n');
            sb.Append(l[i].Length > width ? l[i].Substring(0, width) + "\u2026" : l[i]);
        }
        if (l.Length > max) sb.Append("\n\u2026 ").Append(l.Length - max).Append(" more lines");
        return sb.ToString();
    }

    // What a tool call is about: the command, the file, the pattern...
    public static string Detail(string name, Dictionary<string, object> input, int maxLines) {
        if (input == null) return "";
        string s;
        switch (name) {
            case "Bash": case "PowerShell":
                return Lines(J.S(input, "command"), maxLines, 400);
            case "Read": case "Write": case "Edit": case "MultiEdit": case "NotebookEdit": {
                string path = J.S(input, "file_path") ?? J.S(input, "notebook_path") ?? "";
                if (maxLines <= 3) return path;
                string body = J.S(input, "content") ?? J.S(input, "new_string");
                return body == null ? path : path + "\n\n" + Lines(body, maxLines, 300);
            }
            case "Glob": case "Grep":
                s = J.S(input, "pattern") ?? "";
                if (J.S(input, "path") != null) s += "   in " + J.S(input, "path");
                return s;
            case "WebFetch": return J.S(input, "url") ?? "";
            case "WebSearch": return J.S(input, "query") ?? "";
            case "Task": case "Agent": return J.S(input, "description") ?? J.S(input, "prompt") ?? "";
            case "Skill": return J.S(input, "skill") ?? "";
            case "ExitPlanMode": return Lines(J.S(input, "plan"), maxLines, 300);
            case "AskUserQuestion": {
                var qs = J.L(input, "questions");
                if (qs == null) break;
                var sb = new StringBuilder();
                foreach (object q in qs) sb.Append(J.S(q, "question")).Append('\n');
                return Lines(sb.ToString().TrimEnd('\n'), maxLines, 300);
            }
        }
        s = J.Write(input);
        return s.Length > 300 ? s.Substring(0, 300) + "\u2026" : s;
    }

    public static string ResultText(object content) {
        if (content is string) return (string)content;
        var list = content as List<object>;
        if (list == null) return "";
        var sb = new StringBuilder();
        foreach (object o in list) {
            string t = J.S(o, "type");
            if (t == "text") sb.Append(J.S(o, "text")).Append('\n');
            else if (t == "image") sb.Append("[image]\n");
        }
        return sb.ToString();
    }

    public static string[] Phrases(string name) {
        switch (name) {
            case "Bash": case "PowerShell": return new[] { "ran a command", "ran {0} commands" };
            case "Read": return new[] { "read a file", "read {0} files" };
            case "Edit": case "MultiEdit": case "NotebookEdit": return new[] { "edited a file", "edited {0} files" };
            case "Write": return new[] { "wrote a file", "wrote {0} files" };
            case "Glob": case "Grep": return new[] { "searched the code", "searched the code {0} times" };
            case "WebFetch": return new[] { "opened a page", "opened {0} pages" };
            case "WebSearch": return new[] { "searched the web", "searched the web {0} times" };
            case "Task": case "Agent": return new[] { "ran an agent", "ran {0} agents" };
            case "TodoWrite": case "TaskCreate": case "TaskUpdate": case "TaskList": return new[] { "updated the to-do list", "updated the to-do list" };
            case "Skill": return new[] { "used a skill", "used {0} skills" };
            case "ToolSearch": return new[] { "loaded tools", "loaded tools" };
            case "AskUserQuestion": return new[] { "asked a question", "asked {0} questions" };
            case "ExitPlanMode": return new[] { "presented a plan", "presented a plan" };
        }
        string p = Pretty(name);
        return new[] { "used " + p, "used " + p + " {0} times" };
    }

    public static string Summary(List<ToolEntry> entries) {
        var order = new List<string>();
        var counts = new Dictionary<string, int>();
        var forms = new Dictionary<string, string[]>();
        int failed = 0;
        bool running = false;
        foreach (var e in entries) {
            string[] ph = Phrases(e.Name);
            if (!counts.ContainsKey(ph[0])) { order.Add(ph[0]); counts[ph[0]] = 0; forms[ph[0]] = ph; }
            counts[ph[0]]++;
            if (e.Error) failed++;
            if (!e.Done) running = true;
        }
        var parts = new List<string>();
        foreach (string k in order) parts.Add(counts[k] == 1 ? k : string.Format(forms[k][1], counts[k]));
        string s = string.Join(", ", parts.ToArray());
        if (s.Length > 0) s = char.ToUpper(s[0]) + s.Substring(1);
        if (failed > 0) s += ", " + failed + " failed";
        if (running) s += "\u2026";
        return s;
    }
}

// "Ran a command, read 2 files >" - click to see each call and the start of its output.
public class ToolGroupBlock : ChatBlock {
    public readonly List<ToolEntry> Entries = new List<ToolEntry>();
    bool open, hot;
    ChatText details;
    const int LineH = 26;

    public ToolGroupBlock() { Cursor = Cursors.Hand; TopGap = 14; }

    public void Add(ToolEntry e) { Entries.Add(e); Refresh2(); }

    public void Refresh2() {
        Invalidate();
        if (open) FillDetails();
        Changed();
    }

    void FillDetails() {
        var r = new StringBuilder(Md.Header());
        for (int i = 0; i < Entries.Count; i++) {
            var e = Entries[i];
            r.Append("\\pard\\sl260\\slmult1\\sa").Append(i == Entries.Count - 1 ? 0 : 160).Append("\\f0\\fs18\\cf1 ");
            Md.Esc(r, ToolText.Pretty(e.Name));
            string d = ToolText.Detail(e.Name, e.Input, 3);
            if (d.Length > 0) {
                r.Append("\\line\\f1\\fs17\\cf3 ");
                Md.Esc(r, d);
            }
            string res = (e.Result ?? "").Trim();
            if (res.Length > 0) {
                r.Append("\\line\\f1\\fs17\\cf").Append(e.Error ? 7 : 2).Append(' ');
                string[] l = res.Replace("\r\n", "\n").Split('\n');
                var sb = new StringBuilder();
                for (int k = 0; k < l.Length && k < 6; k++) {
                    if (k > 0) sb.Append('\n');
                    sb.Append(l[k].Length > 160 ? l[k].Substring(0, 160) + "\u2026" : l[k]);
                }
                if (l.Length > 6) sb.Append("\n\u2026");
                Md.Esc(r, sb.ToString());
            }
            if (i < Entries.Count - 1) r.Append("\\par\r\n");
        }
        r.Append('}');
        details.SetContent(r.ToString(), null);
    }

    public override int Arrange(int width) {
        if (!open || details == null) return LineH;
        details.Location = new Point(18, LineH + 4);
        details.Fit(width - 18);
        return LineH + 4 + details.Height + 6;
    }

    protected override void OnPaint(PaintEventArgs e) {
        var g = e.Graphics;
        g.Clear(ChatColors.Bg);
        string s = ToolText.Summary(Entries);
        Color c = hot ? ChatColors.Text : ChatColors.Muted;
        Size sz = TextRenderer.MeasureText(g, s, ChatFonts.Body, new Size(Width - 20, LineH), TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis);
        TextRenderer.DrawText(g, s, ChatFonts.Body, new Rectangle(0, 0, Width - 20, LineH), c,
            TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPadding);
        ChatDraw.Chevron(g, Math.Min(Width - 14, sz.Width + 4), LineH / 2f, open, c);
        if (open) using (var p = new Pen(ChatColors.BoxBorder, 1.5f)) g.DrawLine(p, 5, LineH + 4, 5, Height - 6);
    }

    protected override void OnMouseMove(MouseEventArgs e) {
        base.OnMouseMove(e);
        bool h = e.Y < LineH;
        if (h != hot) { hot = h; Cursor = h ? Cursors.Hand : Cursors.Default; Invalidate(); }
    }
    protected override void OnMouseLeave(EventArgs e) { base.OnMouseLeave(e); hot = false; Invalidate(); }
    protected override void OnMouseUp(MouseEventArgs e) {
        base.OnMouseUp(e);
        if (e.Button != MouseButtons.Left || e.Y >= LineH) return;
        open = !open;
        if (open && details == null) details = NewText(ChatColors.Bg);
        if (details != null) details.Visible = open;
        if (open) FillDetails();
        Invalidate();
        Changed();
    }
}

public class ChatButton : Control {
    bool hot;
    public bool Primary;
    public ChatButton(string text, bool primary) {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer |
                 ControlStyles.ResizeRedraw | ControlStyles.SupportsTransparentBackColor, true);
        SetStyle(ControlStyles.Selectable, false);
        BackColor = Color.Transparent;
        Font = ChatFonts.Body;
        Text = text;
        Primary = primary;
        Cursor = Cursors.Hand;
        Size = new Size(TextRenderer.MeasureText(text, Font).Width + 30, 32);
    }
    protected override void OnMouseEnter(EventArgs e) { hot = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { hot = false; Invalidate(); base.OnMouseLeave(e); }
    protected override void OnPaint(PaintEventArgs e) {
        var r = new RectangleF(0.5f, 0.5f, Width - 1.5f, Height - 1.5f);
        if (Primary) ChatDraw.Box(e.Graphics, r, 8, hot ? ChatColors.AccentHot : ChatColors.Accent, Color.Empty);
        else ChatDraw.Box(e.Graphics, r, 8, hot ? ChatColors.Hover : Color.Empty, ChatColors.BoxBorderLit);
        TextRenderer.DrawText(e.Graphics, Text, Font, ClientRectangle, Primary ? Color.White : ChatColors.Text,
            TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine);
    }
}

public class PermissionEventArgs : EventArgs {
    public readonly string Choice;   // allow, always, deny
    public PermissionEventArgs(string choice) { Choice = choice; }
}

// ------------------------------------------------------------------ diffs
// One row of a diff. Kind: ' ' unchanged, '-' removed, '+' added, '~' skipped lines. Num is the line number in the
// old file for '-' and in the new file otherwise; 0 when unknown.
public class DiffLine {
    public char Kind; public int Num; public string Text;
    public DiffLine(char kind, int num, string text) { Kind = kind; Num = num; Text = text; }
}

public static class LineDiff {
    static string[] SplitLines(string s) {
        s = (s ?? "").Replace("\r\n", "\n");
        if (s.EndsWith("\n")) s = s.Substring(0, s.Length - 1);
        return s.Length == 0 ? new string[0] : s.Split('\n');
    }

    // Line diff of a -> b, numbering from oldStart / newStart (0: no numbers).
    public static List<DiffLine> Compare(string a, string b, int oldStart, int newStart) {
        string[] A = SplitLines(a), B = SplitLines(b);
        var res = new List<DiffLine>();
        int o = oldStart, n = newStart;
        int pre = 0;
        while (pre < A.Length && pre < B.Length && A[pre] == B[pre]) pre++;
        int suf = 0;
        while (suf < A.Length - pre && suf < B.Length - pre && A[A.Length - 1 - suf] == B[B.Length - 1 - suf]) suf++;
        for (int i = 0; i < pre; i++) { res.Add(new DiffLine(' ', n, B[i])); o = Next(o); n = Next(n); }
        int rn = A.Length - pre - suf, rm = B.Length - pre - suf;
        if ((long)rn * rm <= 4000000) {
            var L = new int[rn + 1, rm + 1];
            for (int i = rn - 1; i >= 0; i--)
                for (int j = rm - 1; j >= 0; j--)
                    L[i, j] = A[pre + i] == B[pre + j] ? L[i + 1, j + 1] + 1 : Math.Max(L[i + 1, j], L[i, j + 1]);
            int x = 0, y = 0;
            while (x < rn || y < rm) {
                if (x < rn && y < rm && A[pre + x] == B[pre + y]) { res.Add(new DiffLine(' ', n, B[pre + y])); x++; y++; o = Next(o); n = Next(n); }
                else if (x < rn && (y >= rm || L[x + 1, y] >= L[x, y + 1])) { res.Add(new DiffLine('-', o, A[pre + x])); x++; o = Next(o); }
                else { res.Add(new DiffLine('+', n, B[pre + y])); y++; n = Next(n); }
            }
        } else {   // too big to compare line by line: all out, all in
            for (int i = 0; i < rn; i++) { res.Add(new DiffLine('-', o, A[pre + i])); o = Next(o); }
            for (int j = 0; j < rm; j++) { res.Add(new DiffLine('+', n, B[pre + j])); n = Next(n); }
        }
        for (int i = B.Length - suf; i < B.Length; i++) { res.Add(new DiffLine(' ', n, B[i])); n = Next(n); }
        return res;
    }

    static int Next(int k) { return k > 0 ? k + 1 : 0; }

    // Keeps `context` unchanged lines around each change; longer unchanged runs become a '~' row.
    public static List<DiffLine> Trim(List<DiffLine> all, int context) {
        var keep = new bool[all.Count];
        for (int i = 0; i < all.Count; i++) {
            if (all[i].Kind == ' ' || all[i].Kind == '~') continue;
            for (int k = Math.Max(0, i - context); k <= Math.Min(all.Count - 1, i + context); k++) keep[k] = true;
        }
        var res = new List<DiffLine>();
        bool skipped = false;
        for (int i = 0; i < all.Count; i++) {
            if (keep[i] || all[i].Kind == '~') {
                if (skipped && res.Count > 0 && res[res.Count - 1].Kind != '~') res.Add(new DiffLine('~', 0, ""));
                skipped = false;
                res.Add(all[i]);
            } else skipped = true;
        }
        return res;
    }

    static string ReadFile(string path) {
        try {
            if (string.IsNullOrEmpty(path) || !File.Exists(path) || new FileInfo(path).Length > 5 * 1024 * 1024) return null;
            return File.ReadAllText(path).Replace("\r\n", "\n");
        } catch (Exception) { return null; }
    }

    // 1-based line where `snippet` starts in `text` (0 if it isn't there).
    static int LineOf(string text, string snippet) {
        if (text == null || string.IsNullOrEmpty(snippet)) return 0;
        int at = text.IndexOf(snippet.Replace("\r\n", "\n"), StringComparison.Ordinal);
        if (at < 0) return 0;
        int line = 1;
        for (int i = 0; i < at; i++) if (text[i] == '\n') line++;
        return line;
    }

    // The change an editing tool is asking to make, or null when the tool doesn't edit files.
    public static List<DiffLine> ForTool(string tool, Dictionary<string, object> input) {
        if (input == null) return null;
        string path = J.S(input, "file_path") ?? J.S(input, "notebook_path");
        switch (tool) {
            case "Edit": {
                string oldS = J.S(input, "old_string") ?? "", newS = J.S(input, "new_string") ?? "";
                int at = LineOf(ReadFile(path), oldS);
                return Trim(Compare(oldS, newS, at, at), 4);
            }
            case "MultiEdit": {
                var edits = J.L(input, "edits");
                if (edits == null) return null;
                string text = ReadFile(path);
                var res = new List<DiffLine>();
                foreach (object e in edits) {
                    string oldS = J.S(e, "old_string") ?? "", newS = J.S(e, "new_string") ?? "";
                    int at = LineOf(text, oldS);
                    if (res.Count > 0) res.Add(new DiffLine('~', 0, ""));
                    res.AddRange(Trim(Compare(oldS, newS, at, at), 4));
                    if (text != null && at > 0) text = text.Replace(oldS.Replace("\r\n", "\n"), newS.Replace("\r\n", "\n"));
                }
                return res;
            }
            case "Write": {
                string current = ReadFile(path);
                return Trim(Compare(current ?? "", J.S(input, "content") ?? "", 1, 1), 3);
            }
            case "NotebookEdit": {
                string src = J.S(input, "new_source") ?? "";
                return J.S(input, "edit_mode") == "delete" ? null : Compare("", src, 0, 0);
            }
        }
        return null;
    }
}

// A diff drawn as rows: line number, +/- and the text, on red or green. Wraps long lines; folds after MaxRows.
public class DiffView : Control {
    static readonly Font Mono = new Font(ChatFonts.MonoFace, 9.5f);
    static readonly Color AddBg = Color.FromArgb(28, 54, 36), DelBg = Color.FromArgb(64, 32, 32);
    static readonly Color AddSign = Color.FromArgb(110, 200, 125), DelSign = Color.FromArgb(240, 120, 112);
    const int MaxRows = 40, PadY = 6;
    readonly List<DiffLine> lines;
    readonly bool numbers;
    readonly int added, removed;
    bool expanded, hotMore;
    float charW;
    int rowH, gutter;
    // laid out: one entry per visual row (a wrapped line takes several)
    readonly List<KeyValuePair<DiffLine, string>> rows = new List<KeyValuePair<DiffLine, string>>();
    readonly List<bool> firstOfLine = new List<bool>();
    int shown;
    Rectangle moreRect;

    public DiffView(List<DiffLine> lines) {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        SetStyle(ControlStyles.Selectable, false);
        BackColor = ChatColors.Box;
        this.lines = lines;
        int maxNum = 0;
        foreach (var l in lines) {
            if (l.Kind == '+') added++;
            if (l.Kind == '-') removed++;
            if (l.Num > maxNum) maxNum = l.Num;
        }
        numbers = maxNum > 0;
        charW = TextRenderer.MeasureText("MMMMMMMMMM", Mono, Size.Empty, TextFormatFlags.NoPadding).Width / 10f;
        rowH = Mono.Height + 2;
        gutter = numbers ? (int)Math.Ceiling(charW * Math.Max(2, maxNum.ToString().Length)) + 12 : 4;
    }

    public int Added { get { return added; } }
    public int Removed { get { return removed; } }
    public event EventHandler Expanded;

    public int Measure(int width) {
        rows.Clear(); firstOfLine.Clear();
        int textX = gutter + 18;
        int perRow = Math.Max(10, (int)((width - textX - 10) / charW));
        foreach (var l in lines) {
            if (l.Kind == '~') { rows.Add(new KeyValuePair<DiffLine, string>(l, "")); firstOfLine.Add(true); continue; }
            string t = l.Text.Replace("\t", "    ");
            if (t.Length == 0) { rows.Add(new KeyValuePair<DiffLine, string>(l, "")); firstOfLine.Add(true); continue; }
            for (int i = 0; i < t.Length; i += perRow) {
                rows.Add(new KeyValuePair<DiffLine, string>(l, t.Substring(i, Math.Min(perRow, t.Length - i))));
                firstOfLine.Add(i == 0);
            }
        }
        shown = expanded || rows.Count <= MaxRows + 4 ? rows.Count : MaxRows;
        int h = PadY * 2 + Math.Max(1, shown) * rowH;
        if (shown < rows.Count) h += rowH + 4;
        return h;
    }

    protected override void OnPaint(PaintEventArgs e) {
        var g = e.Graphics;
        g.Clear(ChatColors.Box);
        var box = new RectangleF(0.5f, 0.5f, Width - 1.5f, Height - 1.5f);
        using (var path = ChatDraw.Round(box, 8)) {
            using (var b = new SolidBrush(ChatColors.CodeBg)) { g.SmoothingMode = SmoothingMode.AntiAlias; g.FillPath(b, path); }
            var clip = g.Clip;
            g.SetClip(path);
            int textX = gutter + 18;
            var flags = TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine | TextFormatFlags.NoPadding;
            if (lines.Count == 0)
                TextRenderer.DrawText(g, "No changes", Mono, new Point(textX, PadY + 1), ChatColors.Faint, flags);
            for (int i = 0; i < shown; i++) {
                var row = rows[i];
                int y = PadY + i * rowH;
                char k = row.Key.Kind;
                if (k == '~') {
                    TextRenderer.DrawText(g, "⋯", Mono, new Point(textX, y + 1), ChatColors.Faint, flags);
                    continue;
                }
                if (k != ' ') using (var b = new SolidBrush(k == '+' ? AddBg : DelBg)) g.FillRectangle(b, 1, y, Width - 2, rowH);
                if (firstOfLine[i]) {
                    if (numbers && row.Key.Num > 0)
                        TextRenderer.DrawText(g, row.Key.Num.ToString(), Mono, new Rectangle(0, y + 1, gutter - 6, rowH), ChatColors.Faint,
                            flags | TextFormatFlags.Right);
                    if (k != ' ') TextRenderer.DrawText(g, k == '+' ? "+" : "−", Mono, new Point(gutter + 4, y + 1), k == '+' ? AddSign : DelSign, flags);
                }
                TextRenderer.DrawText(g, row.Value, Mono, new Point(textX, y + 1), k == ' ' ? ChatColors.Muted : ChatColors.CodeText, flags);
            }
            if (shown < rows.Count) {
                int y = PadY + shown * rowH + 2;
                int total = 0;
                foreach (var l in lines) if (l.Kind != '~') total++;
                string label = "Show all " + total + " lines";
                Size sz = TextRenderer.MeasureText(label, ChatFonts.Small);
                moreRect = new Rectangle(textX - 6, y, sz.Width + 12, rowH);
                if (hotMore) ChatDraw.Box(g, moreRect, 5, ChatColors.Hover, Color.Empty);
                TextRenderer.DrawText(g, label, ChatFonts.Small, moreRect, hotMore ? ChatColors.Text : ChatColors.Link,
                    TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix);
            } else moreRect = Rectangle.Empty;
            g.Clip = clip;
            using (var p = new Pen(ChatColors.BoxBorder)) g.DrawPath(p, path);
        }
    }

    protected override void OnMouseMove(MouseEventArgs e) {
        base.OnMouseMove(e);
        bool h = moreRect.Contains(e.Location);
        if (h != hotMore) { hotMore = h; Cursor = h ? Cursors.Hand : Cursors.Default; Invalidate(); }
    }
    protected override void OnMouseLeave(EventArgs e) { base.OnMouseLeave(e); hotMore = false; Invalidate(); }
    protected override void OnMouseUp(MouseEventArgs e) {
        base.OnMouseUp(e);
        if (e.Button != MouseButtons.Left || !moreRect.Contains(e.Location)) return;
        expanded = true; hotMore = false; Cursor = Cursors.Default;
        if (Expanded != null) Expanded(this, EventArgs.Empty);
    }
}

// A request from claude that waits on the user: a permission card or a question.
public abstract class RequestBlock : ChatBlock {
    public string RequestId { get; protected set; }
    public abstract bool Pending { get; }
    public abstract void Cancel();
}

// "Allow Claude to run this command?" with Allow / Always allow / Deny. Shrinks to one line once answered.
public class PermissionBlock : RequestBlock {
    public readonly string Tool;
    public readonly Dictionary<string, object> Input;
    public readonly List<object> Suggestions;
    public event EventHandler<PermissionEventArgs> Decided;
    readonly string title, action;
    readonly ChatText detail;
    readonly DiffView diff;    // for tools that edit a file, in place of detail
    readonly string diffPath;
    readonly List<ChatButton> buttons = new List<ChatButton>();
    string outcome;
    const int Pad = 16, PathH = 22;

    public PermissionBlock(string requestId, string tool, string display, Dictionary<string, object> input, List<object> suggestions, string description) {
        RequestId = requestId; Tool = tool ?? "tool"; Input = input; Suggestions = suggestions;
        TopGap = 16;
        switch (Tool) {
            case "Bash": case "PowerShell": action = "run a command"; break;
            case "Write": action = (File.Exists(J.S(input, "file_path") ?? "") ? "overwrite " : "create ") + FileName(); break;
            case "Edit": case "MultiEdit": case "NotebookEdit": action = "edit " + FileName(); break;
            case "WebFetch": action = "open a page"; break;
            default: action = "use " + ToolText.Pretty(display ?? Tool); break;
        }
        title = Tool == "ExitPlanMode" ? "Claude's plan is ready. Start on it?" :
                "Allow Claude to " + (action == "run a command" ? "run this command" : action == "open a page" ? "open this page" : action) + "?";
        detail = NewText(ChatColors.Box);
        List<DiffLine> lines = null;
        try { lines = LineDiff.ForTool(Tool, input); } catch (Exception) { }
        if (lines != null) {
            diff = new DiffView(lines);
            diff.Expanded += (s, e) => Changed();
            Controls.Add(diff);
            diffPath = J.S(input, "file_path") ?? J.S(input, "notebook_path") ?? "";
            detail.Visible = false;
        } else {
            string d = ToolText.Detail(Tool, input, 14);
            if (d.Length == 0) d = description ?? "";
            detail.SetContent(Md.CodeRtf(d), null);
        }
        AddButton(Tool == "ExitPlanMode" ? "Start" : "Allow", "allow", true);
        if (suggestions != null && suggestions.Count > 0) AddButton(AlwaysLabel(), "always", false);
        AddButton(Tool == "ExitPlanMode" ? "Keep planning" : "Deny", "deny", false);
    }

    string FileName() {
        string p = J.S(Input, "file_path") ?? J.S(Input, "notebook_path");
        return string.IsNullOrEmpty(p) ? "a file" : Path.GetFileName(p);
    }

    string AlwaysLabel() {
        foreach (object s in Suggestions)
            if (J.S(s, "type") == "setMode" && J.S(s, "mode") == "acceptEdits") return "Allow all edits";
        return "Always allow";
    }

    void AddButton(string text, string choice, bool primary) {
        var b = new ChatButton(text, primary);
        b.Click += (s, e) => Decide(choice);
        buttons.Add(b);
        Controls.Add(b);
    }

    public void Decide(string choice) {
        if (outcome != null) return;
        outcome = (choice == "deny" ? "You didn't let Claude " : "You let Claude ") + action;
        if (Tool == "ExitPlanMode") outcome = choice == "deny" ? "Kept planning" : "Started on the plan";
        Close();
        if (Decided != null) Decided(this, new PermissionEventArgs(choice));
    }

    public override void Cancel() {
        if (outcome != null) return;
        outcome = "No longer needed: " + action;
        Close();
    }

    void Close() {
        foreach (var b in buttons) b.Dispose();
        buttons.Clear();
        detail.Visible = false;
        if (diff != null) diff.Visible = false;
        Cursor = Cursors.Default;
        Invalidate();
        Changed();
    }

    public override bool Pending { get { return outcome == null; } }

    public override int Arrange(int width) {
        if (outcome != null) return 24;
        int y = Pad + 30;
        if (diff != null) {
            y += PathH;
            int h = diff.Measure(width - 2 * Pad);
            diff.SetBounds(Pad, y, width - 2 * Pad, h);
            diff.Invalidate();
            y += h + 14;
        } else {
            detail.Location = new Point(Pad, y);
            detail.Fit(width - 2 * Pad);
            y += detail.Height + 14;
        }
        int x = Pad;
        foreach (var b in buttons) { b.Location = new Point(x, y); x += b.Width + 8; }
        return y + 32 + Pad;
    }

    protected override void OnPaint(PaintEventArgs e) {
        var g = e.Graphics;
        g.Clear(ChatColors.Bg);
        if (outcome != null) {
            TextRenderer.DrawText(g, outcome, ChatFonts.Body, new Rectangle(0, 0, Width, Height), ChatColors.Muted,
                TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPadding);
            return;
        }
        ChatDraw.Box(g, new RectangleF(0.5f, 0.5f, Width - 1.5f, Height - 1.5f), 12, ChatColors.Box, ChatColors.BoxBorderLit);
        TextRenderer.DrawText(g, title, ChatFonts.Bold, new Rectangle(Pad, Pad, Width - 2 * Pad, 24), ChatColors.Bright,
            TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPadding);
        if (diff != null) {   // the file, then "+3 -1"
            var flags = TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine | TextFormatFlags.NoPadding;
            int y = Pad + 30;
            int right = Width - Pad;
            string del = diff.Removed > 0 ? "\u2212" + diff.Removed : "", add = diff.Added > 0 ? "+" + diff.Added : "";
            Size ds = TextRenderer.MeasureText(g, del, ChatFonts.Small, Size.Empty, flags);
            Size adds = TextRenderer.MeasureText(g, add, ChatFonts.Small, Size.Empty, flags);
            TextRenderer.DrawText(g, del, ChatFonts.Small, new Point(right - ds.Width, y + 2), Color.FromArgb(240, 120, 112), flags);
            TextRenderer.DrawText(g, add, ChatFonts.Small, new Point(right - ds.Width - (del.Length > 0 ? 8 : 0) - adds.Width, y + 2), Color.FromArgb(110, 200, 125), flags);
            TextRenderer.DrawText(g, diffPath, ChatFonts.Small, new Rectangle(Pad, y + 2, Math.Max(10, right - ds.Width - adds.Width - 20 - Pad), 18),
                ChatColors.Muted, flags | TextFormatFlags.PathEllipsis);
        }
    }
}

// One choice in a QuestionBlock: a radio or check mark, the label and its description.
public class OptionRow : Control {
    public readonly string Label, Description;
    public readonly bool Multi;
    bool selected, hot;
    const int TextX = 38;
    const TextFormatFlags Wrap = TextFormatFlags.WordBreak | TextFormatFlags.NoPrefix | TextFormatFlags.TextBoxControl;
    public OptionRow(string label, string description, bool multi) {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        SetStyle(ControlStyles.Selectable, false);
        BackColor = ChatColors.Box;
        Label = label ?? ""; Description = description ?? ""; Multi = multi;
        Cursor = Cursors.Hand;
    }
    public bool Selected { get { return selected; } set { if (selected != value) { selected = value; Invalidate(); } } }
    int LabelHeight(int tw) { return TextRenderer.MeasureText(Label.Length == 0 ? " " : Label, ChatFonts.Bold, new Size(tw, int.MaxValue), Wrap).Height; }
    public int Measure(int width) {
        int tw = Math.Max(40, width - TextX - 12);
        int h = 10 + LabelHeight(tw);
        if (Description.Length > 0) h += 2 + TextRenderer.MeasureText(Description, ChatFonts.Small, new Size(tw, int.MaxValue), Wrap).Height;
        return Math.Max(40, h + 10);
    }
    protected override void OnMouseEnter(EventArgs e) { hot = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { hot = false; Invalidate(); base.OnMouseLeave(e); }
    protected override void OnPaint(PaintEventArgs e) {
        var g = e.Graphics;
        g.Clear(BackColor);
        Color border = selected ? ChatColors.Accent : hot ? ChatColors.BoxBorderLit : ChatColors.BoxBorder;
        ChatDraw.Box(g, new RectangleF(0.5f, 0.5f, Width - 1.5f, Height - 1.5f), 8, hot || selected ? ChatColors.Hover : Color.Empty, border);
        int tw = Math.Max(40, Width - TextX - 12);
        int lh = LabelHeight(tw);
        float my = 10 + Math.Min(lh, ChatFonts.Bold.Height) / 2f;
        var mark = new RectangleF(14, my - 7, 14, 14);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        using (var p = new Pen(selected ? ChatColors.Accent : ChatColors.Muted, 1.4f)) {
            if (Multi) {
                using (var path = ChatDraw.Round(mark, 3)) {
                    if (selected) using (var b = new SolidBrush(ChatColors.Accent)) g.FillPath(b, path);
                    g.DrawPath(p, path);
                }
                if (selected) using (var w = new Pen(Color.White, 1.8f)) {
                    w.StartCap = LineCap.Round; w.EndCap = LineCap.Round; w.LineJoin = LineJoin.Round;
                    g.DrawLines(w, new[] { new PointF(mark.X + 3.5f, my), new PointF(mark.X + 6, my + 3), new PointF(mark.X + 10.5f, my - 3) });
                }
            } else {
                g.DrawEllipse(p, mark);
                if (selected) using (var b = new SolidBrush(ChatColors.Accent)) g.FillEllipse(b, mark.X + 3.5f, mark.Y + 3.5f, 7, 7);
            }
        }
        TextRenderer.DrawText(g, Label, ChatFonts.Bold, new Rectangle(TextX, 10, tw, lh), ChatColors.Bright, Wrap);
        if (Description.Length > 0)
            TextRenderer.DrawText(g, Description, ChatFonts.Small, new Rectangle(TextX, 12 + lh, tw, Height - 12 - lh), ChatColors.Muted, Wrap);
    }
}

public class QuestionEventArgs : EventArgs {
    public readonly Dictionary<string, object> Answers;   // question text -> answer; null when skipped
    public QuestionEventArgs(Dictionary<string, object> answers) { Answers = answers; }
}

// AskUserQuestion: each question with its options as rows, an "Other" box, and Submit / Skip.
// The answers go back to claude in updatedInput.answers, keyed by the question text.
public class QuestionBlock : RequestBlock {
    class Q {
        public string Text, Header;
        public bool Multi;
        public readonly List<OptionRow> Rows = new List<OptionRow>();
        public TextBox Other;
        public Rectangle HeaderRect, TextRect, OtherRect;
    }
    public readonly Dictionary<string, object> Input;
    public event EventHandler<QuestionEventArgs> Answered;
    readonly List<Q> qs = new List<Q>();
    readonly ChatButton submit, skip;
    string outcome;
    const int Pad = 16;
    const TextFormatFlags Wrap = TextFormatFlags.WordBreak | TextFormatFlags.NoPrefix | TextFormatFlags.TextBoxControl;

    public QuestionBlock(string requestId, Dictionary<string, object> input) {
        RequestId = requestId; Input = input;
        TopGap = 16;
        var list = J.L(input, "questions");
        if (list != null) foreach (object o in list) {
            var q = new Q { Text = J.S(o, "question") ?? "", Header = J.S(o, "header") ?? "", Multi = J.B(o, "multiSelect") };
            var opts = J.L(o, "options");
            if (opts != null) foreach (object op in opts) {
                var row = new OptionRow(J.S(op, "label") ?? (op as string) ?? "", J.S(op, "description"), q.Multi);
                Q qq = q;
                row.Click += (s, e) => Pick(qq, row);
                q.Rows.Add(row);
                Controls.Add(row);
            }
            q.Other = new TextBox();
            q.Other.BorderStyle = BorderStyle.None;
            q.Other.BackColor = ChatColors.Box; q.Other.ForeColor = ChatColors.Bright; q.Other.Font = ChatFonts.Body;
            ChatNative.CueBanner(q.Other, q.Rows.Count > 0 ? "Other (type your own answer)" : "Type your answer");
            Q oq = q;
            q.Other.TextChanged += (s, e) => {
                if (!oq.Multi && oq.Other.Text.Trim().Length > 0) foreach (var r in oq.Rows) r.Selected = false;
                UpdateSubmit();
            };
            q.Other.KeyDown += (s, e) => {
                if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; e.Handled = true; TrySubmit(); }
            };
            q.Other.GotFocus += (s, e) => Invalidate();
            q.Other.LostFocus += (s, e) => Invalidate();
            Controls.Add(q.Other);
            qs.Add(q);
        }
        submit = new ChatButton("Submit", false);
        submit.Click += (s, e) => TrySubmit();
        skip = new ChatButton("Skip", false);
        skip.Click += (s, e) => Finish(null);
        Controls.Add(submit);
        Controls.Add(skip);
        UpdateSubmit();
    }

    void Pick(Q q, OptionRow row) {
        if (outcome != null) return;
        if (q.Multi) row.Selected = !row.Selected;
        else {
            foreach (var r in q.Rows) r.Selected = r == row;
            q.Other.Text = "";
            if (qs.Count == 1) { TrySubmit(); return; }   // one single-choice question: a click answers it
        }
        UpdateSubmit();
    }

    string Answer(Q q) {
        var parts = new List<string>();
        foreach (var r in q.Rows) if (r.Selected) parts.Add(r.Label);
        string other = q.Other.Text.Trim();
        if (other.Length > 0) parts.Add(other);
        return string.Join(", ", parts.ToArray());
    }

    bool Complete() {
        foreach (var q in qs) if (Answer(q).Length == 0) return false;
        return true;
    }

    void UpdateSubmit() {
        bool ok = Complete();
        if (submit.Primary != ok) { submit.Primary = ok; submit.Invalidate(); }
    }

    void TrySubmit() {
        if (outcome != null) return;
        if (!Complete()) {
            foreach (var q in qs) if (Answer(q).Length == 0) { q.Other.Focus(); break; }
            return;
        }
        var answers = new Dictionary<string, object>();
        foreach (var q in qs) answers[q.Text] = Answer(q);
        Finish(answers);
    }

    void Finish(Dictionary<string, object> answers) {
        if (outcome != null) return;
        if (answers == null) outcome = "You skipped Claude's question";
        else {
            var vals = new List<string>();
            foreach (var q in qs) vals.Add(Answer(q));
            outcome = "You answered: " + string.Join("; ", vals.ToArray());
        }
        Close();
        if (Answered != null) Answered(this, new QuestionEventArgs(answers));
    }

    public override void Cancel() {
        if (outcome != null) return;
        outcome = "No longer needed: Claude's question";
        Close();
    }

    void Close() {
        var all = new Control[Controls.Count];
        Controls.CopyTo(all, 0);
        foreach (var c in all) c.Dispose();
        Invalidate();
        Changed();
    }

    public override bool Pending { get { return outcome == null; } }

    public override int Arrange(int width) {
        if (outcome != null) return 24;
        int inner = width - 2 * Pad;
        int y = Pad + 30;
        foreach (var q in qs) {
            if (q.Header.Length > 0) {
                int hw = TextRenderer.MeasureText(q.Header, ChatFonts.Small).Width + 14;
                q.HeaderRect = new Rectangle(Pad, y, Math.Min(inner, hw), 20);
                y += 26;
            } else q.HeaderRect = Rectangle.Empty;
            int th = q.Text.Length == 0 ? 0 : TextRenderer.MeasureText(q.Text, ChatFonts.Body, new Size(inner, int.MaxValue), Wrap).Height;
            q.TextRect = new Rectangle(Pad, y, inner, th);
            y += th + (th > 0 ? 10 : 0);
            foreach (var r in q.Rows) {
                int h = r.Measure(inner);
                r.SetBounds(Pad, y, inner, h);
                y += h + 6;
            }
            q.OtherRect = new Rectangle(Pad, y, inner, 36);
            q.Other.SetBounds(Pad + 14, y + (36 - q.Other.Height) / 2, inner - 28, q.Other.Height);
            y += 36 + 18;
        }
        y -= 4;
        submit.Location = new Point(Pad, y);
        skip.Location = new Point(submit.Right + 8, y);
        return y + 32 + Pad;
    }

    protected override void OnPaint(PaintEventArgs e) {
        var g = e.Graphics;
        g.Clear(ChatColors.Bg);
        if (outcome != null) {
            TextRenderer.DrawText(g, outcome, ChatFonts.Body, new Rectangle(0, 0, Width, Height), ChatColors.Muted,
                TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPadding);
            return;
        }
        ChatDraw.Box(g, new RectangleF(0.5f, 0.5f, Width - 1.5f, Height - 1.5f), 12, ChatColors.Box, ChatColors.BoxBorderLit);
        TextRenderer.DrawText(g, qs.Count > 1 ? "Claude has some questions" : "Claude has a question", ChatFonts.Bold,
            new Rectangle(Pad, Pad, Width - 2 * Pad, 24), ChatColors.Bright,
            TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPadding);
        foreach (var q in qs) {
            if (!q.HeaderRect.IsEmpty) {
                ChatDraw.Box(g, q.HeaderRect, 6, ChatColors.Hover, Color.Empty);
                TextRenderer.DrawText(g, q.Header, ChatFonts.Small, q.HeaderRect, ChatColors.Muted,
                    TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis);
            }
            if (q.TextRect.Height > 0) TextRenderer.DrawText(g, q.Text, ChatFonts.Body, q.TextRect, ChatColors.Text, Wrap);
            ChatDraw.Box(g, q.OtherRect, 8, Color.Empty, q.Other.Focused ? ChatColors.BoxBorderLit : ChatColors.BoxBorder);
        }
    }
}

// A boxed message from the launcher itself, e.g. "Claude stopped".
public class NoticeBlock : ChatBlock {
    readonly string title;
    readonly bool error;
    readonly ChatText body;
    const int Pad = 14;
    public NoticeBlock(string title, string text, bool error) {
        this.title = title; this.error = error;
        body = NewText(ChatColors.Bg);
        body.SetContent(Md.PlainRtf(text ?? "", 2, 19), null);
        body.Visible = !string.IsNullOrEmpty(text);
    }
    public override int Arrange(int width) {
        if (!body.Visible) return Pad * 2 + 20;
        body.Location = new Point(Pad, Pad + 26);
        body.Fit(width - 2 * Pad);
        return Pad + 26 + body.Height + Pad;
    }
    protected override void OnPaint(PaintEventArgs e) {
        var g = e.Graphics;
        g.Clear(ChatColors.Bg);
        ChatDraw.Box(g, new RectangleF(0.5f, 0.5f, Width - 1.5f, Height - 1.5f), 12, Color.Empty, error ? Color.FromArgb(110, ChatColors.Danger) : ChatColors.BoxBorder);
        TextRenderer.DrawText(g, title, ChatFonts.Bold, new Rectangle(Pad, Pad, Width - 2 * Pad, 22), ChatColors.Bright,
            TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPadding);
    }
}

// A single muted line, e.g. "Interrupted".
public class LineBlock : ChatBlock {
    readonly string text;
    public LineBlock(string text) { this.text = text; TopGap = 14; }
    public override int Arrange(int width) { return 22; }
    protected override void OnPaint(PaintEventArgs e) {
        e.Graphics.Clear(ChatColors.Bg);
        TextRenderer.DrawText(e.Graphics, text, ChatFonts.Small, ClientRectangle, ChatColors.Faint,
            TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPadding);
    }
}

// The spinner while Claude works.
public class BusyBlock : ChatBlock {
    static readonly string[] Frames = { "\u00B7", "\u2722", "\u2733", "\u2736", "\u273B", "\u273D", "\u273B", "\u2736", "\u2733", "\u2722" };
    readonly System.Windows.Forms.Timer timer = new System.Windows.Forms.Timer();
    int frame;
    DateTime since;
    public string Label = "Thinking";
    static readonly Font Spark = new Font("Segoe UI Symbol", 12f);
    public BusyBlock() {
        TopGap = 14;
        timer.Interval = 120;
        timer.Tick += (s, e) => { frame++; Invalidate(); };
    }
    public void Begin() { since = DateTime.Now; frame = 0; timer.Start(); }
    public void End() { timer.Stop(); }
    public override int Arrange(int width) { return 26; }
    protected override void OnPaint(PaintEventArgs e) {
        var g = e.Graphics;
        g.Clear(ChatColors.Bg);
        TextRenderer.DrawText(g, Frames[frame % Frames.Length], Spark, new Rectangle(0, 0, 22, Height), ChatColors.Accent,
            TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPadding);
        int secs = (int)(DateTime.Now - since).TotalSeconds;
        string dots = new string('.', (frame / 4) % 4);
        TextRenderer.DrawText(g, Label + dots.PadRight(3) + "  " + secs + "s", ChatFonts.Body, new Rectangle(28, 0, Width - 28, Height), ChatColors.Muted,
            TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPadding);
    }
    protected override void Dispose(bool disposing) { if (disposing) timer.Dispose(); base.Dispose(disposing); }
}

// An image attached to a message: base64 data for claude and a small thumbnail to show.
public class ChatImage : IDisposable {
    public string MediaType, Data;   // Data is dropped once sent
    public Bitmap Thumb;              // null when it can't be decoded here (e.g. WebP)
    const int MaxSide = 2000, MaxBytes = 3750000;   // the API takes up to 5 MB of base64 per image
    const long MaxFile = 50L * 1024 * 1024;

    public void Dispose() { if (Thumb != null) { Thumb.Dispose(); Thumb = null; } Data = null; }

    public static bool IsImageFile(string path) {
        switch ((Path.GetExtension(path) ?? "").ToLowerInvariant()) {
            case ".png": case ".jpg": case ".jpeg": case ".gif": case ".webp": case ".bmp": case ".tif": case ".tiff": return true;
        }
        return false;
    }

    static string TypeOf(string path) {
        switch ((Path.GetExtension(path) ?? "").ToLowerInvariant()) {
            case ".png": return "image/png";
            case ".jpg": case ".jpeg": return "image/jpeg";
            case ".gif": return "image/gif";
            case ".webp": return "image/webp";
        }
        return null;   // decoded and re-encoded as PNG
    }

    public static ChatImage FromFile(string path) {
        try {
            if (new FileInfo(path).Length > MaxFile) return null;
            byte[] bytes = File.ReadAllBytes(path);
            string type = TypeOf(path);
            Image img = null;
            try { img = Image.FromStream(new MemoryStream(bytes)); } catch (Exception) { }
            if (img == null) {
                if (type == "image/webp" && bytes.Length <= MaxBytes)
                    return new ChatImage { MediaType = type, Data = Convert.ToBase64String(bytes) };
                return null;
            }
            using (img) return Encode(img, bytes, type);
        } catch (Exception) { return null; }
    }

    public static ChatImage FromBytes(byte[] bytes, string type) {
        try { using (var img = Image.FromStream(new MemoryStream(bytes))) return Encode(img, bytes, type); }
        catch (Exception) { return null; }
    }

    public static ChatImage FromImage(Image img) {
        try { return Encode(img, null, null); } catch (Exception) { return null; }
    }

    // For a message loaded from a transcript: only the thumbnail is kept.
    public static ChatImage FromBase64(string type, string data) {
        var c = new ChatImage { MediaType = type };
        try { using (var img = Image.FromStream(new MemoryStream(Convert.FromBase64String(data ?? "")))) c.Thumb = MakeThumb(img); }
        catch (Exception) { }
        return c;
    }

    static ChatImage Encode(Image img, byte[] original, string type) {
        var c = new ChatImage();
        c.Thumb = MakeThumb(img);
        if (original != null && type != null && original.Length <= MaxBytes && Math.Max(img.Width, img.Height) <= MaxSide) {
            c.MediaType = type;
            c.Data = Convert.ToBase64String(original);
            return c;
        }
        using (var scaled = Scale(img, MaxSide)) {
            byte[] bytes;
            using (var ms = new MemoryStream()) { scaled.Save(ms, ImageFormat.Png); bytes = ms.ToArray(); }
            c.MediaType = "image/png";
            if (bytes.Length > MaxBytes) {
                for (long q = 90; q >= 50 && bytes.Length > MaxBytes; q -= 20) bytes = Jpeg(scaled, q);
                c.MediaType = "image/jpeg";
            }
            c.Data = Convert.ToBase64String(bytes);
        }
        return c;
    }

    static Bitmap Scale(Image img, int max) {
        int w = img.Width, h = img.Height;
        double f = Math.Min(1.0, (double)max / Math.Max(w, h));
        int nw = Math.Max(1, (int)Math.Round(w * f)), nh = Math.Max(1, (int)Math.Round(h * f));
        var b = new Bitmap(nw, nh, PixelFormat.Format32bppArgb);
        using (var g = Graphics.FromImage(b)) {
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
            g.DrawImage(img, 0, 0, nw, nh);
        }
        return b;
    }

    static byte[] Jpeg(Image img, long quality) {
        ImageCodecInfo codec = null;
        foreach (var ci in ImageCodecInfo.GetImageEncoders()) if (ci.MimeType == "image/jpeg") codec = ci;
        using (var flat = new Bitmap(img.Width, img.Height, PixelFormat.Format24bppRgb)) {
            using (var g = Graphics.FromImage(flat)) { g.Clear(Color.White); g.DrawImage(img, 0, 0, img.Width, img.Height); }
            using (var ms = new MemoryStream()) {
                var ps = new EncoderParameters(1);
                ps.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, quality);
                flat.Save(ms, codec, ps);
                return ms.ToArray();
            }
        }
    }

    static Bitmap MakeThumb(Image img) {
        double f = Math.Min(1.0, Math.Min(320.0 / img.Width, 200.0 / img.Height));
        int w = Math.Max(1, (int)(img.Width * f)), h = Math.Max(1, (int)(img.Height * f));
        var b = new Bitmap(w, h, PixelFormat.Format32bppArgb);
        using (var g = Graphics.FromImage(b)) {
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
            g.DrawImage(img, 0, 0, w, h);
        }
        return b;
    }

    // Draws the thumbnail into r with rounded corners (or a placeholder when there is none).
    public void Draw(Graphics g, Rectangle r) {
        g.SmoothingMode = SmoothingMode.AntiAlias;
        using (var path = ChatDraw.Round(r, 8)) {
            if (Thumb != null) {
                var clip = g.Clip;
                g.SetClip(path);
                g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                g.DrawImage(Thumb, r);
                g.Clip = clip;
            } else {
                using (var b = new SolidBrush(ChatColors.Hover)) g.FillPath(b, path);
                string label = string.IsNullOrEmpty(MediaType) ? "image" : MediaType.Replace("image/", "").ToUpperInvariant();
                TextRenderer.DrawText(g, label, ChatFonts.Small, r, ChatColors.Muted,
                    TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix);
            }
            using (var p = new Pen(ChatColors.BoxBorder)) g.DrawPath(p, path);
        }
    }

    // Size of a thumbnail drawn h pixels high.
    public Size SizeAt(int h) {
        if (Thumb == null) return new Size(h, h);
        int w = (int)Math.Round((double)Thumb.Width * h / Thumb.Height);
        return new Size(Math.Max(h * 2 / 3, Math.Min(h * 3, w)), h);
    }
}

// The images attached to the message being written, each with a remove button. Wraps onto more rows.
public class AttachmentStrip : Control {
    public readonly List<ChatImage> Items = new List<ChatImage>();
    public event EventHandler ItemsChanged;
    const int H = 60, Gap = 8;
    readonly List<Rectangle> tiles = new List<Rectangle>();
    int hot = -1;

    public AttachmentStrip() {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        SetStyle(ControlStyles.Selectable, false);
        BackColor = ChatColors.Box;
    }

    public void Add(ChatImage img) { Items.Add(img); Layout2(Width); Invalidate(); if (ItemsChanged != null) ItemsChanged(this, EventArgs.Empty); }

    // Hands the images over (to the message being sent) and empties the strip.
    public List<ChatImage> Take() {
        var list = new List<ChatImage>(Items);
        Items.Clear();
        tiles.Clear();
        hot = -1;
        Invalidate();
        if (ItemsChanged != null) ItemsChanged(this, EventArgs.Empty);
        return list;
    }

    // Lays the tiles out for this width and returns the height they need.
    public int Layout2(int width) {
        tiles.Clear();
        int x = 0, y = 0;
        foreach (var it in Items) {
            Size s = it.SizeAt(H);
            if (s.Width > width) s.Width = Math.Max(20, width);
            if (x > 0 && x + s.Width > width) { x = 0; y += H + Gap; }
            tiles.Add(new Rectangle(x, y, s.Width, H));
            x += s.Width + Gap;
        }
        return Items.Count == 0 ? 0 : y + H;
    }

    Rectangle CloseRect(Rectangle t) { return new Rectangle(t.Right - 22, t.Top + 4, 18, 18); }

    protected override void OnResize(EventArgs e) { base.OnResize(e); Layout2(Width); }

    protected override void OnPaint(PaintEventArgs e) {
        var g = e.Graphics;
        g.Clear(BackColor);
        for (int i = 0; i < Items.Count && i < tiles.Count; i++) {
            Items[i].Draw(g, tiles[i]);
            Rectangle c = CloseRect(tiles[i]);
            g.SmoothingMode = SmoothingMode.AntiAlias;
            using (var b = new SolidBrush(i == hot ? Color.FromArgb(235, 20, 20, 20) : Color.FromArgb(190, 20, 20, 20))) g.FillEllipse(b, c);
            using (var p = new Pen(i == hot ? Color.White : ChatColors.Text, 1.5f)) {
                p.StartCap = LineCap.Round; p.EndCap = LineCap.Round;
                float cx = c.X + c.Width / 2f, cy = c.Y + c.Height / 2f;
                g.DrawLine(p, cx - 3.5f, cy - 3.5f, cx + 3.5f, cy + 3.5f);
                g.DrawLine(p, cx + 3.5f, cy - 3.5f, cx - 3.5f, cy + 3.5f);
            }
        }
    }

    protected override void OnMouseMove(MouseEventArgs e) {
        base.OnMouseMove(e);
        int h = -1;
        for (int i = 0; i < tiles.Count; i++) if (CloseRect(tiles[i]).Contains(e.Location)) h = i;
        if (h != hot) { hot = h; Cursor = h >= 0 ? Cursors.Hand : Cursors.Default; Invalidate(); }
    }
    protected override void OnMouseLeave(EventArgs e) { base.OnMouseLeave(e); hot = -1; Invalidate(); }
    protected override void OnMouseUp(MouseEventArgs e) {
        base.OnMouseUp(e);
        if (e.Button != MouseButtons.Left || hot < 0 || hot >= Items.Count) return;
        Items[hot].Dispose();
        Items.RemoveAt(hot);
        hot = -1;
        Cursor = Cursors.Default;
        Layout2(Width);
        Invalidate();
        if (ItemsChanged != null) ItemsChanged(this, EventArgs.Empty);
    }
}

// The message box. Raises PasteRequested before a paste (Ctrl+V, Shift+Insert or the menu) so images can be taken.
// Draws its own placeholder while empty (a multiline TextBox has no cue banner, and a label on top hides the caret).
public class ComposerInput : TextBox {
    public Func<bool> PasteRequested;   // returns true when it handled the paste
    public string Cue = "";
    public Color CueColor = Color.Gray;
    protected override void WndProc(ref Message m) {
        if (m.Msg == 0x0302 && PasteRequested != null && PasteRequested()) return;   // WM_PASTE
        base.WndProc(ref m);
        if (m.Msg == 0x000F && TextLength == 0 && Cue.Length > 0) {   // WM_PAINT
            using (var g = Graphics.FromHwnd(Handle))
                TextRenderer.DrawText(g, Cue, Font, new Rectangle(1, 0, ClientSize.Width - 1, ClientSize.Height), CueColor, BackColor,
                    TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis | TextFormatFlags.TextBoxControl);
        }
    }
    protected override void OnTextChanged(EventArgs e) { base.OnTextChanged(e); if (TextLength <= 1) Invalidate(); }
}

// ------------------------------------------------------------------ @ file mentions
// The files and folders of a project for "@" completion: git ls-files when it's a repo (so .gitignore applies), else a
// walk that skips build and dependency folders. Built on a worker thread, cached per folder and refreshed after 30 s.
public static class FileIndex {
    class Entry { public string[] Paths; public DateTime Built; public bool Building; }
    static readonly Dictionary<string, Entry> cache = new Dictionary<string, Entry>(StringComparer.OrdinalIgnoreCase);
    static readonly object gate = new object();
    static readonly HashSet<string> Skip = new HashSet<string>(StringComparer.OrdinalIgnoreCase) {
        "node_modules", "bin", "obj", "dist", "build", "out", "target", "packages", "__pycache__", "venv", "coverage" };
    const int MaxEntries = 50000;

    // Relative paths with '/', folders ending in '/'; null until the first build is done, then ready() runs (on a worker thread).
    public static string[] Get(string dir, Action ready) {
        lock (gate) {
            Entry e;
            if (!cache.TryGetValue(dir, out e)) { e = new Entry(); cache[dir] = e; }
            if ((e.Paths == null || (DateTime.Now - e.Built).TotalSeconds > 30) && !e.Building) {
                e.Building = true;
                Entry entry = e;
                var t = new Thread(() => {
                    string[] paths;
                    try { paths = Build(dir); } catch (Exception) { paths = new string[0]; }
                    bool first;
                    lock (gate) { first = entry.Paths == null; entry.Paths = paths; entry.Built = DateTime.Now; entry.Building = false; }
                    if (first && ready != null) ready();
                });
                t.IsBackground = true;
                t.Start();
            }
            return e.Paths;
        }
    }

    static string[] Build(string dir) {
        var files = GitFiles(dir) ?? WalkFiles(dir);
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var list = new List<string>();
        foreach (string f in files) {
            for (int i = f.IndexOf('/'); i > 0; i = f.IndexOf('/', i + 1)) { string d = f.Substring(0, i + 1); if (seen.Add(d)) list.Add(d); }
            if (seen.Add(f)) list.Add(f);
            if (list.Count >= MaxEntries) break;
        }
        return list.ToArray();
    }

    static List<string> GitFiles(string dir) {
        try {
            var si = new ProcessStartInfo("git", "ls-files -co --exclude-standard -z");
            si.UseShellExecute = false; si.CreateNoWindow = true; si.WorkingDirectory = dir;
            si.RedirectStandardOutput = true; si.RedirectStandardError = true; si.StandardOutputEncoding = Encoding.UTF8;
            using (var p = Process.Start(si)) {
                p.ErrorDataReceived += (s, e) => { };
                p.BeginErrorReadLine();
                string all = p.StandardOutput.ReadToEnd();
                if (!p.WaitForExit(10000)) { try { p.Kill(); } catch (Exception) { } return null; }
                if (p.ExitCode != 0) return null;
                var res = new List<string>();
                foreach (string s in all.Split('\0')) if (s.Length > 0) res.Add(s);
                return res;
            }
        } catch (Exception) { return null; }
    }

    static List<string> WalkFiles(string root) {
        var res = new List<string>();
        var queue = new Queue<string>();
        queue.Enqueue("");
        while (queue.Count > 0 && res.Count < MaxEntries) {
            string rel = queue.Dequeue();
            string full = rel.Length == 0 ? root : Path.Combine(root, rel);
            try {
                foreach (string d in Directory.GetDirectories(full)) {
                    string name = Path.GetFileName(d);
                    if (name.StartsWith(".") || Skip.Contains(name)) continue;
                    queue.Enqueue(rel + name + "/");
                }
                foreach (string f in Directory.GetFiles(full)) res.Add(rel + Path.GetFileName(f));
            } catch (Exception) { }
        }
        return res;
    }

    static bool Subsequence(string s, string q) {
        int j = 0;
        for (int i = 0; i < s.Length && j < q.Length; i++) if (s[i] == q[j]) j++;
        return j == q.Length;
    }

    // The best matches for q: path starts with it, then the name does, the name contains it, the path does, and
    // its letters in order. With no query, the top-level entries.
    public static List<string> Find(string[] paths, string q, int max) {
        q = (q ?? "").Replace('\\', '/').ToLowerInvariant();
        var scored = new List<KeyValuePair<int, string>>();
        foreach (string p in paths) {
            string lp = p.ToLowerInvariant();
            string trimmed = lp.TrimEnd('/');
            int score;
            if (q.Length == 0) score = trimmed.IndexOf('/') < 0 ? (p.EndsWith("/") ? 0 : 1) : -1;
            else {
                string name = trimmed.Substring(trimmed.LastIndexOf('/') + 1);
                if (lp.StartsWith(q)) score = 0;
                else if (name.StartsWith(q)) score = 1;
                else if (name.Contains(q)) score = 2;
                else if (lp.Contains(q)) score = 3;
                else if (Subsequence(lp, q)) score = 4;
                else score = -1;
            }
            if (score >= 0 && lp != q) scored.Add(new KeyValuePair<int, string>(score, p));   // not the folder just completed
        }
        scored.Sort((a, b) => a.Key != b.Key ? a.Key.CompareTo(b.Key) :
                              a.Value.Length != b.Value.Length ? a.Value.Length.CompareTo(b.Value.Length) :
                              string.Compare(a.Value, b.Value, StringComparison.OrdinalIgnoreCase));
        var res = new List<string>();
        for (int i = 0; i < scored.Count && i < max; i++) res.Add(scored[i].Value);
        return res;
    }
}

// ------------------------------------------------------------------ ! shell commands
public static class Shells {
    static string bash;
    static bool looked;

    // Git for Windows' bash, which Claude Code uses too (never WSL's bash in System32); null if there is none.
    public static string GitBash() {
        if (looked) return bash;
        looked = true;
        string env = Environment.GetEnvironmentVariable("CLAUDE_CODE_GIT_BASH_PATH");
        if (!string.IsNullOrEmpty(env) && File.Exists(env)) return bash = env;
        foreach (string d in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(';')) {
            try {
                if (d.Trim().Length == 0 || !File.Exists(Path.Combine(d.Trim(), "git.exe"))) continue;
                string b = Path.GetFullPath(Path.Combine(d.Trim(), "..", "bin", "bash.exe"));
                if (File.Exists(b)) return bash = b;
            } catch (Exception) { }
        }
        foreach (string root in new[] { Environment.GetEnvironmentVariable("ProgramW6432"), Environment.GetEnvironmentVariable("ProgramFiles"),
                                         Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs") }) {
            if (string.IsNullOrEmpty(root)) continue;
            string b = Path.Combine(root, "Git", "bin", "bash.exe");
            if (File.Exists(b)) return bash = b;
        }
        return null;
    }

    // One argument for a Windows command line (the rules CommandLineToArgvW and the C runtime use).
    public static string Quote(string a) {
        var sb = new StringBuilder("\"");
        int slashes = 0;
        foreach (char c in a) {
            if (c == '\\') { slashes++; continue; }
            if (c == '"') { sb.Append('\\', slashes * 2 + 1); sb.Append('"'); }
            else { sb.Append('\\', slashes); sb.Append(c); }
            slashes = 0;
        }
        sb.Append('\\', slashes * 2);
        return sb.Append('"').ToString();
    }
}

// A "!" command: "$ command", its output (live while it runs) and how it ended. Its Context() goes to Claude with the
// next message, in the tags the terminal uses for the same thing.
public class BashBlock : ChatBlock {
    public readonly string Command;
    public event EventHandler Finished;
    readonly ChatText output;
    readonly StringBuilder all = new StringBuilder(), stdout = new StringBuilder(), stderr = new StringBuilder();
    readonly object gate = new object();
    readonly System.Windows.Forms.Timer timer = new System.Windows.Forms.Timer();
    readonly bool live;
    Process proc;
    string shell = "";
    bool running, exited, dirty, killed, expanded, hotMore, truncated;
    int exitCode;
    DateTime started;
    Rectangle moreRect;
    const int Pad = 14, HeadH = 26, FoldLines = 30, MaxChars = 30000;
    static readonly Regex Ansi = new Regex(@"\x1B\[[0-9;?]*[ -/]*[@-~]|\x1B\][^\x07]*\x07");
    static readonly Font Mono = new Font(ChatFonts.MonoFace, 9.5f);

    // live: run here (Start); otherwise one shown from a transcript (SetOutput).
    public BashBlock(string command, bool live) {
        Command = command ?? "";
        this.live = live;
        TopGap = 16;
        output = NewText(ChatColors.CodeBg);
        output.Visible = false;
        timer.Interval = 200;
        timer.Tick += (s, e) => Tick();
    }

    public bool Running { get { return running; } }

    public void Start(string dir) {
        var si = new ProcessStartInfo();
        si.UseShellExecute = false; si.CreateNoWindow = true;
        si.RedirectStandardOutput = true; si.RedirectStandardError = true; si.RedirectStandardInput = true;
        si.StandardOutputEncoding = Encoding.UTF8; si.StandardErrorEncoding = Encoding.UTF8;
        si.WorkingDirectory = dir != null && Directory.Exists(dir) ? dir : Environment.CurrentDirectory;
        string b = Shells.GitBash();
        if (b != null) { si.FileName = b; si.Arguments = "-c " + Shells.Quote(Command); shell = "bash"; }
        else {
            si.FileName = "powershell.exe";
            si.Arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand " +
                Convert.ToBase64String(Encoding.Unicode.GetBytes("[Console]::OutputEncoding = [Text.Encoding]::UTF8\n" + Command));
            shell = "PowerShell";
        }
        si.EnvironmentVariables["NO_COLOR"] = "1";
        proc = new Process();
        proc.StartInfo = si;
        proc.EnableRaisingEvents = true;
        proc.OutputDataReceived += (s, e) => Append(e.Data, false);
        proc.ErrorDataReceived += (s, e) => Append(e.Data, true);
        Process p = proc;
        proc.Exited += (s, e) => {
            try { p.WaitForExit(); } catch (Exception) { }   // until the output streams are drained too
            lock (gate) { try { exitCode = p.ExitCode; } catch (Exception) { exitCode = -1; } exited = true; }
        };
        started = DateTime.Now;
        running = true;
        try {
            proc.Start();
            try { proc.StandardInput.Close(); } catch (Exception) { }   // a command that reads input gets end-of-file
            proc.BeginOutputReadLine();
            proc.BeginErrorReadLine();
        } catch (Exception ex) {
            lock (gate) { all.Append("Couldn't start " + shell + ": " + ex.Message); stderr.Append(ex.Message); exitCode = -1; exited = true; }
        }
        timer.Start();
        Changed();
    }

    void Append(string line, bool err) {
        if (line == null) return;
        line = Ansi.Replace(line, "");
        lock (gate) {
            if (all.Length >= MaxChars) { truncated = true; return; }
            all.Append(line).Append('\n');
            (err ? stderr : stdout).Append(line).Append('\n');
            dirty = true;
        }
    }

    public void Stop() {
        if (!running || proc == null) return;
        killed = true;
        try {
            var k = new ProcessStartInfo("taskkill.exe", "/T /F /PID " + proc.Id);
            k.UseShellExecute = false; k.CreateNoWindow = true;
            Process.Start(k);
        } catch (Exception) { try { proc.Kill(); } catch (Exception) { } }
    }

    void Tick() {
        bool done, show;
        lock (gate) { done = exited; show = dirty; dirty = false; }
        if (show || done) ShowOutput();
        if (done) {
            timer.Stop();
            running = false;
            Changed();
            if (Finished != null) Finished(this, EventArgs.Empty);
        } else Invalidate();   // the seconds counter
    }

    // A command and output from a transcript.
    public void SetOutput(string outText, string errText) {
        lock (gate) {
            if (!string.IsNullOrEmpty(outText)) { stdout.Append(outText); all.Append(outText.TrimEnd('\n')).Append('\n'); }
            if (!string.IsNullOrEmpty(errText)) { stderr.Append(errText); all.Append(errText.TrimEnd('\n')).Append('\n'); }
        }
        ShowOutput();
        Changed();
    }

    void ShowOutput() {
        string text;
        lock (gate) text = all.ToString().TrimEnd('\n').TrimStart('\n');
        if (truncated) text += "\n… (output cut off here)";
        output.Visible = text.Length > 0;
        if (text.Length == 0) return;
        string[] lines = text.Split('\n');
        if (!expanded && lines.Length > FoldLines + 4) text = string.Join("\n", lines, 0, FoldLines);
        output.SetContent(Md.CodeRtf(text), null);
    }

    int LineCount() { lock (gate) return all.ToString().TrimEnd('\n').Split('\n').Length; }

    public string Context() {
        lock (gate) {
            string o = stdout.ToString().TrimEnd('\n'), e = stderr.ToString().TrimEnd('\n');
            if (truncated) o += "\n(output cut off here)";
            if (killed) e += (e.Length > 0 ? "\n" : "") + "(stopped by the user)";
            return "<bash-input>" + Command + "</bash-input>\n<bash-stdout>" + o + "</bash-stdout><bash-stderr>" + e + "</bash-stderr>";
        }
    }

    public override int Arrange(int width) {
        int y = HeadH + 6;
        if (output.Visible) {
            output.Location = new Point(Pad, y + 8);
            output.Fit(width - 2 * Pad);
            y += output.Height + 16;
        }
        bool folded = output.Visible && !expanded && LineCount() > FoldLines + 4;
        moreRect = folded ? new Rectangle(Pad - 6, y - 4, TextRenderer.MeasureText("Show all " + LineCount() + " lines", ChatFonts.Small).Width + 12, 22) : Rectangle.Empty;
        if (folded) y += 22;
        if (live && !running) y += 20;   // the note under it
        return y;
    }

    protected override void OnPaint(PaintEventArgs e) {
        var g = e.Graphics;
        g.Clear(ChatColors.Bg);
        var flags = TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine | TextFormatFlags.NoPadding | TextFormatFlags.VerticalCenter;
        string status;
        Color sc = ChatColors.Faint;
        if (running) status = "Running" + new string('.', (int)(DateTime.Now - started).TotalSeconds % 4) + "  " + (int)(DateTime.Now - started).TotalSeconds + "s";
        else if (killed) { status = "Stopped"; sc = ChatColors.Danger; }
        else if (live && exitCode != 0) { status = "Exit code " + exitCode; sc = ChatColors.Danger; }
        else status = shell;
        Size ss = TextRenderer.MeasureText(g, status, ChatFonts.Small, Size.Empty, flags);
        TextRenderer.DrawText(g, status, ChatFonts.Small, new Rectangle(Width - ss.Width, 0, ss.Width, HeadH), sc, flags);
        TextRenderer.DrawText(g, "!", Mono, new Rectangle(0, 0, 14, HeadH), Color.FromArgb(253, 93, 177), flags);
        TextRenderer.DrawText(g, Command, Mono, new Rectangle(16, 0, Math.Max(10, Width - ss.Width - 28), HeadH), ChatColors.Bright, flags | TextFormatFlags.EndEllipsis);
        int y = HeadH + 6;
        if (output.Visible) {
            ChatDraw.Box(g, new RectangleF(0.5f, y + 0.5f, Width - 1.5f, output.Height + 15), 8, ChatColors.CodeBg, ChatColors.BoxBorder);
            y += output.Height + 16;
        }
        if (!moreRect.IsEmpty) {
            if (hotMore) ChatDraw.Box(g, moreRect, 5, ChatColors.Hover, Color.Empty);
            TextRenderer.DrawText(g, "Show all " + LineCount() + " lines", ChatFonts.Small, moreRect, hotMore ? ChatColors.Text : ChatColors.Link,
                TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix);
            y += 22;
        }
        if (live && !running)
            TextRenderer.DrawText(g, "Claude sees this command and its output with your next message", ChatFonts.Small,
                new Rectangle(0, y, Width, 20), ChatColors.Faint, flags | TextFormatFlags.EndEllipsis);
    }

    protected override void OnMouseMove(MouseEventArgs e) {
        base.OnMouseMove(e);
        bool h = moreRect.Contains(e.Location);
        if (h != hotMore) { hotMore = h; Cursor = h ? Cursors.Hand : Cursors.Default; Invalidate(); }
    }
    protected override void OnMouseUp(MouseEventArgs e) {
        base.OnMouseUp(e);
        if (e.Button != MouseButtons.Left || !moreRect.Contains(e.Location)) return;
        expanded = true; hotMore = false; Cursor = Cursors.Default;
        ShowOutput();
        Changed();
    }
    protected override void Dispose(bool disposing) {
        if (disposing) { timer.Dispose(); Stop(); }
        base.Dispose(disposing);
    }
}

public class ComposerBox : Panel {
    public bool Lit, Shell;   // Shell: the message is a ! command
    public ComposerBox() {
        SetStyle(ControlStyles.OptimizedDoubleBuffer | ControlStyles.AllPaintingInWmPaint | ControlStyles.ResizeRedraw | ControlStyles.UserPaint, true);
        BackColor = ChatColors.Bg;
        Cursor = Cursors.IBeam;
    }
    protected override void OnPaint(PaintEventArgs e) {
        e.Graphics.Clear(ChatColors.Bg);
        Color border = Shell ? Color.FromArgb(253, 93, 177) : Lit ? ChatColors.BoxBorderLit : ChatColors.BoxBorder;
        ChatDraw.Box(e.Graphics, new RectangleF(0.5f, 0.5f, Width - 1.5f, Height - 1.5f), 16, ChatColors.Box, border);
    }
}

public class SendButton : Control {
    public bool Active, Stop;
    bool hot;
    public SendButton() {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        SetStyle(ControlStyles.Selectable, false);
        BackColor = ChatColors.Box;
        Cursor = Cursors.Hand;
        Size = new Size(32, 32);
    }
    protected override void OnMouseEnter(EventArgs e) { hot = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { hot = false; Invalidate(); base.OnMouseLeave(e); }
    protected override void OnPaint(PaintEventArgs e) {
        var g = e.Graphics;
        g.Clear(BackColor);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        Color fill = Stop ? (hot ? Color.White : ChatColors.Text) : Active ? (hot ? ChatColors.AccentHot : ChatColors.Accent) : Color.FromArgb(66, 66, 64);
        using (var b = new SolidBrush(fill)) g.FillEllipse(b, 0.5f, 0.5f, Width - 1.5f, Height - 1.5f);
        float cx = Width / 2f, cy = Height / 2f;
        if (Stop) {
            using (var b = new SolidBrush(ChatColors.Bg)) g.FillRectangle(b, cx - 5, cy - 5, 10, 10);
            return;
        }
        using (var p = new Pen(Active ? Color.White : Color.FromArgb(140, 140, 136), 2f)) {
            p.StartCap = LineCap.Round; p.EndCap = LineCap.Round; p.LineJoin = LineJoin.Round;
            g.DrawLine(p, cx, cy + 6, cx, cy - 6);
            g.DrawLines(p, new[] { new PointF(cx - 5, cy - 1), new PointF(cx, cy - 6), new PointF(cx + 5, cy - 1) });
        }
    }
}

// ------------------------------------------------------------------ the view
public class ChatView : UserControl {
    public event EventHandler BusyChanged;
    public event EventHandler SessionChanged;

    static readonly string BaseArgs = "-p --input-format stream-json --output-format stream-json --verbose " +
                                      "--include-partial-messages --permission-prompt-tool stdio";
    static readonly string[][] Modes = {
        new[] { "default", "Ask before edits" }, new[] { "acceptEdits", "Edit automatically" },
        new[] { "plan", "Plan mode" }, new[] { "auto", "Auto mode" }
    };
    static readonly string[] DefaultCommands = { "compact", "context", "init", "review", "security-review", "run" };
    const int MaxBlocks = 500;

    readonly ChatScroller scroller;
    readonly Panel column, bottom;
    readonly ComposerBox composer;
    readonly ComposerInput input;
    readonly AttachmentStrip attach;
    readonly Label status, modelLabel, modeLabel, remoteLabel;
    readonly SendButton send;
    readonly ListBox slash;
    readonly System.Windows.Forms.Timer liveTimer;
    readonly List<ChatBlock> blocks = new List<ChatBlock>();
    readonly Dictionary<string, KeyValuePair<ToolGroupBlock, ToolEntry>> tools = new Dictionary<string, KeyValuePair<ToolGroupBlock, ToolEntry>>();
    readonly ClaudeProcess claude = new ClaudeProcess();
    BusyBlock busyBlock;
    AssistantBlock live;
    StringBuilder liveText;
    bool liveDirty;
    ToolGroupBlock lastTools;
    string dir, startArgs, mode = "default";
    bool busy, stopping, interrupted, textThisTurn, followTail = true, reflowQueued, history;
    int pending;
    List<string> commands = new List<string>(DefaultCommands);
    // replies to our control requests, by request id: (response, error)
    readonly Dictionary<string, Action<Dictionary<string, object>, string>> replies = new Dictionary<string, Action<Dictionary<string, object>, string>>();
    // the models claude offers (from "initialize"), shared by all chats: value, display name, description, resolved id, overflow
    static List<string[]> knownModels;
    static readonly string[][] FallbackModels = {
        new[] { "default", "Default (recommended)", "", "", "" }, new[] { "opus", "Opus", "", "", "" },
        new[] { "sonnet", "Sonnet", "", "", "" }, new[] { "haiku", "Haiku", "", "", "" }
    };

    // The model picked in this chat ("opus", "default", a full id...), or null for claude's own default.
    // Kept when claude restarts, and passed on when the pane switches to the terminal.
    public string ModelChoice { get; set; }

    // Messages sent from the box, oldest first, for Up / Down; browse is the one shown (-1: the draft).
    readonly List<string> sent = new List<string>();
    int browse = -1;
    string draft = "";
    bool recalling;
    const int MaxSent = 200;

    // ! commands: the one running, and those finished since the last message (sent along with the next one)
    BashBlock shellRun, lastShell;
    readonly List<string> shellContext = new List<string>();
    // Remote Control: on for this chat (from the setting, or the footer menu); the session's link and connection state
    bool remoteOn;
    string remoteUrl, remoteState;

    // The name to give this chat's Remote Control session; setting it turns Remote Control on once claude starts
    // (and again whenever claude restarts, unless it's turned off from the footer). Null: off.
    string remoteName;
    public string RemoteName { get { return remoteName; } set { remoteName = value; remoteOn = value != null; } }

    // the list above the box shows / commands, or files for an @ mention starting at fileStart
    bool fileMode;
    int fileStart;

    public string SessionId { get; private set; }
    public string Model { get; private set; }
    public bool Busy { get { return busy; } }
    public bool Running { get { return claude.Running; } }

    public ChatView() {
        ClaudeProcess.Init();
        BackColor = ChatColors.Bg;
        DoubleBuffered = true;

        scroller = new ChatScroller();
        scroller.Dock = DockStyle.Fill;
        scroller.BackColor = ChatColors.Bg;
        column = new Panel();
        column.BackColor = ChatColors.Bg;
        scroller.Controls.Add(column);

        bottom = new Panel();
        bottom.Dock = DockStyle.Bottom;
        bottom.Height = 100;
        bottom.BackColor = ChatColors.Bg;

        composer = new ComposerBox();
        input = new ComposerInput();
        input.Multiline = true; input.AcceptsReturn = true; input.WordWrap = true;
        input.BorderStyle = BorderStyle.None; input.ScrollBars = ScrollBars.None;
        input.BackColor = ChatColors.Box; input.ForeColor = ChatColors.Bright; input.Font = ChatFonts.Body;
        input.Cue = "Type / for commands, @ for files, ! for a shell command";
        input.CueColor = ChatColors.Faint;
        composer.Click += (s, e) => input.Focus();
        send = new SendButton();
        send.Click += (s, e) => SendOrStop();
        attach = new AttachmentStrip();
        attach.Visible = false;
        attach.ItemsChanged += (s, e) => UpdateComposer();
        composer.Controls.Add(attach);
        composer.Controls.Add(input);
        composer.Controls.Add(send);
        input.PasteRequested = PasteImages;
        foreach (Control c in new Control[] { composer, input, attach, send }) {
            c.AllowDrop = true;
            c.DragEnter += OnDragEnter;
            c.DragDrop += OnDragDrop;
        }

        status = NewFooterLabel(ChatColors.Faint);
        status.AutoSize = false; status.AutoEllipsis = true;
        modelLabel = NewFooterLabel(ChatColors.Muted);
        modelLabel.Cursor = Cursors.Hand;
        modelLabel.MouseEnter += (s, e) => modelLabel.ForeColor = ChatColors.Bright;
        modelLabel.MouseLeave += (s, e) => modelLabel.ForeColor = ChatColors.Muted;
        modelLabel.Click += (s, e) => ShowModelMenu();
        modeLabel = NewFooterLabel(ChatColors.Muted);
        modeLabel.Cursor = Cursors.Hand;
        modeLabel.MouseEnter += (s, e) => modeLabel.ForeColor = ChatColors.Bright;
        modeLabel.MouseLeave += (s, e) => modeLabel.ForeColor = ChatColors.Muted;
        modeLabel.Click += (s, e) => ShowModeMenu();
        remoteLabel = NewFooterLabel(ChatColors.Muted);
        remoteLabel.Cursor = Cursors.Hand;
        remoteLabel.Visible = false;
        remoteLabel.Click += (s, e) => ShowRemoteMenu();
        bottom.Controls.Add(remoteLabel);
        bottom.Controls.Add(composer);
        bottom.Controls.Add(status);
        bottom.Controls.Add(modelLabel);
        bottom.Controls.Add(modeLabel);

        slash = new ListBox();
        slash.DrawMode = DrawMode.OwnerDrawFixed; slash.ItemHeight = 28; slash.IntegralHeight = false;
        slash.BorderStyle = BorderStyle.FixedSingle; slash.BackColor = ChatColors.Box; slash.ForeColor = ChatColors.Text;
        slash.Font = ChatFonts.Body; slash.TabStop = false; slash.Visible = false;
        slash.DrawItem += DrawSlashItem;
        slash.MouseClick += (s, e) => { CompleteSlash(false); input.Focus(); };

        Controls.Add(scroller);
        Controls.Add(bottom);
        Controls.Add(slash);
        slash.BringToFront();

        input.TextChanged += (s, e) => { UpdateComposer(); UpdateSlash(); };
        input.KeyDown += InputKeyDown;
        input.PreviewKeyDown += (s, e) => { if (e.KeyCode == Keys.Tab && (slash.Visible || e.Shift)) e.IsInputKey = true; };
        input.GotFocus += (s, e) => { composer.Lit = true; composer.Invalidate(); };
        input.LostFocus += (s, e) => { composer.Lit = false; composer.Invalidate(); slash.Visible = false; };
        scroller.Resize += (s, e) => Reflow();
        scroller.UserScrolled += (s, e) => followTail = AtEnd();
        bottom.Resize += (s, e) => LayoutBottom();

        liveTimer = new System.Windows.Forms.Timer();
        liveTimer.Interval = 90;
        liveTimer.Tick += (s, e) => FlushLive();

        claude.Message += (s, e) => OnMessage(e.Data);
        claude.Exited += (s, e) => OnExited();
        UpdateFooter();
        UpdateComposer();
    }

    Label NewFooterLabel(Color c) {
        var l = new Label();
        l.AutoSize = true; l.Font = ChatFonts.Small; l.ForeColor = c; l.BackColor = ChatColors.Bg;
        l.TextAlign = ContentAlignment.MiddleLeft;
        return l;
    }

    // ---- public API
    public void Start(string workingDir, string extraArgs) {
        dir = workingDir;
        startArgs = extraArgs ?? "";
        StartProcess(startArgs);
    }

    public void FocusInput() { if (input.CanFocus) input.Focus(); }

    public void SendText(string text) { SendText(text, null); }

    public void SendText(string text, List<ChatImage> images) {
        text = (text ?? "").Trim();
        if (images == null) images = new List<ChatImage>();
        if (text.Length == 0 && images.Count == 0) return;
        if (!EnsureRunning()) { foreach (var im in images) im.Dispose(); return; }
        var content = new List<object>();
        foreach (var im in images) {
            if (im.Data == null) continue;
            content.Add(J.Obj("type", "image", "source", J.Obj("type", "base64", "media_type", im.MediaType, "data", im.Data)));
        }
        if (shellContext.Count > 0 && !text.StartsWith("/")) {   // ! commands run since the last message, as the terminal reports them (a /command waits)
            content.Add(J.Obj("type", "text", "text", string.Join("\n", shellContext.ToArray())));
            shellContext.Clear();
        }
        if (text.Length > 0) content.Add(J.Obj("type", "text", "text", text));
        var msg = J.Obj("type", "user", "message", J.Obj("role", "user", "content", content));
        string json = J.Write(msg);
        foreach (var im in images) im.Data = null;   // only the thumbnail is needed from here on
        AddBlock(new UserBlock(text, images));
        lastTools = null;
        followTail = true;
        if (!claude.Send(json)) {
            AddNotice("Couldn't reach Claude", "The message wasn't sent. Try again in a moment.", true);
            return;
        }
        pending++;
        SetBusy(true);
    }

    public void Interrupt() {
        if (!busy || !claude.Running) return;
        interrupted = true;
        SendControl("interrupt", null);
    }

    // Asks claude to finish and exit; Running turns false once it has.
    public void Shutdown() {
        stopping = true;
        if (busy) SendControl("interrupt", null);
        claude.CloseInput();
    }

    // Shutdown, then waits up to ms for claude to exit before killing it.
    public void StopAndWait(int ms) {
        Shutdown();
        if (!claude.WaitForExit(ms)) claude.Kill();
    }

    public void Kill() { stopping = true; claude.Kill(); }

    public void ShowNotice(string title, string text) { AddNotice(title, text, true); }

    // Shows an earlier conversation from its transcript (~/.claude/projects/<folder>/<session>.jsonl).
    public void LoadHistory(string file) {
        var items = new List<Dictionary<string, object>>();
        try {
            using (var fs = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
            using (var rd = new StreamReader(fs, Encoding.UTF8)) {
                string line;
                while ((line = rd.ReadLine()) != null) {
                    if (line.IndexOf("\"type\":\"user\"", StringComparison.Ordinal) < 0 &&
                        line.IndexOf("\"type\":\"assistant\"", StringComparison.Ordinal) < 0 &&
                        line.IndexOf("\"compact_boundary\"", StringComparison.Ordinal) < 0) continue;
                    Dictionary<string, object> o;
                    try { o = J.Parse(line) as Dictionary<string, object>; } catch (Exception) { continue; }
                    if (o == null) continue;
                    string t = J.S(o, "type");
                    if (t != "user" && t != "assistant" && t != "system") continue;
                    if (J.B(o, "isSidechain") || J.B(o, "isMeta")) continue;
                    items.Add(o);
                }
            }
        } catch (Exception) { return; }
        int from = Math.Max(0, items.Count - 300);
        history = true;
        try {
            if (from > 0) AddBlock(new LineBlock("Earlier messages aren't shown"));
            for (int i = from; i < items.Count; i++) {
                var o = items[i];
                string t = J.S(o, "type");
                if (t == "assistant") HandleAssistant(J.D(o, "message"));
                else if (t == "user") {
                    if (J.B(o, "isCompactSummary")) { AddBlock(new LineBlock("Earlier messages were summarized")); lastTools = null; continue; }
                    HandleUser(J.D(o, "message"));
                } else if (J.S(o, "subtype") == "compact_boundary") { AddBlock(new LineBlock("Conversation compacted")); lastTools = null; }
            }
        } finally { history = false; }
        live = null; lastTools = null; textThisTurn = false;
        foreach (var kv in tools.Values) kv.Value.Done = true;   // calls cut short in an earlier run
        followTail = true;
        UpdateFooter();
        QueueReflow();
    }

    // ---- process
    void StartProcess(string extra) {
        stopping = false;
        string args = BaseArgs + (mode != "default" ? " --permission-mode " + mode : "") +
                      (!string.IsNullOrEmpty(ModelChoice) && ModelChoice != "default" ? " --model " + ModelChoice : "") +
                      (string.IsNullOrEmpty(extra) ? "" : " " + extra);
        replies.Clear();
        try {
            claude.Start(args, dir);
            status.Text = "";
            SendControl("initialize", null, OnInitialized);
        } catch (Exception ex) {
            AddNotice("Couldn't start Claude", ex.Message, true);
            status.Text = "Claude isn't running";
        }
        LayoutBottom();
    }

    bool EnsureRunning() {
        if (claude.Running) return true;
        if (dir == null) return false;
        StartProcess(SessionId != null ? "--resume " + SessionId : startArgs);
        return claude.Running;
    }

    void SendControl(string subtype, Dictionary<string, object> extra) { SendControl(subtype, extra, null); }

    // reply, if given, gets the response (or an error message) once claude answers.
    void SendControl(string subtype, Dictionary<string, object> extra, Action<Dictionary<string, object>, string> reply) {
        var req = J.Obj("subtype", subtype);
        if (extra != null) foreach (var kv in extra) req[kv.Key] = kv.Value;
        string id = "req_" + Guid.NewGuid().ToString("N");
        if (reply != null) replies[id] = reply;
        if (!claude.Send(J.Write(J.Obj("type", "control_request", "request_id", id, "request", req)))) {
            replies.Remove(id);
            if (reply != null) reply(null, "Claude isn't running");
        }
    }

    void HandleControlResponse(Dictionary<string, object> m) {
        var r = J.D(m, "response");
        string id = J.S(r, "request_id");
        Action<Dictionary<string, object>, string> reply;
        if (id == null || !replies.TryGetValue(id, out reply)) return;
        replies.Remove(id);
        if (J.S(r, "subtype") == "error") reply(null, J.S(r, "error") ?? "Claude couldn't do that");
        else reply(J.D(r, "response") ?? new Dictionary<string, object>(), null);
    }

    // claude's answer to "initialize": the models to offer, and the commands for the / list before the first message.
    void OnInitialized(Dictionary<string, object> r, string error) {
        if (remoteOn) EnableRemote();
        if (error != null || r == null) return;
        var models = J.L(r, "models");
        if (models != null && models.Count > 0) {
            var list = new List<string[]>();
            foreach (object o in models) {
                string v = J.S(o, "value");
                if (string.IsNullOrEmpty(v)) continue;
                list.Add(new[] { v, J.S(o, "displayName") ?? v, J.S(o, "description") ?? "", J.S(o, "resolvedModel") ?? "", J.B(o, "overflow") ? "1" : "" });
            }
            if (list.Count > 0) knownModels = list;
        }
        var cmds = J.L(r, "commands");
        if (cmds != null && cmds.Count > 0) {
            var names = new List<string>();
            foreach (object c in cmds) { string n = J.S(c, "name") ?? (c as string); if (!string.IsNullOrEmpty(n)) names.Add(n.TrimStart('/')); }
            if (names.Count > 0) commands = names;
        }
        if (Model == null) {   // show what will answer, before the first reply says so
            string cur = ModelChoice ?? "default";
            foreach (var mm in knownModels ?? new List<string[]>()) if (mm[0] == cur && mm[3].Length > 0) { Model = mm[3]; UpdateFooter(); break; }
        }
    }

    void OnExited() {
        bool expected = stopping;
        pending = 0;
        live = null;
        SetBusy(false);
        foreach (var b in blocks) { var p = b as RequestBlock; if (p != null) p.Cancel(); }
        if (expected) return;
        string err = claude.ErrorText.Trim();
        if (err.Length > 700) err = "\u2026" + err.Substring(err.Length - 700);
        AddNotice("Claude stopped", (err.Length > 0 ? err + "\n\n" : "") + "Send a message to start it again.", true);
        status.Text = "Claude isn't running";
    }

    // ---- messages from claude
    void OnMessage(Dictionary<string, object> m) {
        if (J.Get(m, "parent_tool_use_id") != null) return;   // a subagent's own steps
        switch (J.S(m, "type")) {
            case "system": HandleSystem(m); break;
            case "stream_event": HandleStream(J.D(m, "event")); break;
            case "assistant": HandleAssistant(J.D(m, "message")); break;
            case "user":
                if (!history && remoteOn && !J.B(m, "isSynthetic") && !J.B(m, "isMeta") && HasText(J.D(m, "message"))) {
                    pending++;   // typed in the Claude app: Claude is answering it
                    SetBusy(true);
                    remoteTurn = true;
                }
                HandleUser(J.D(m, "message"));
                remoteTurn = false;
                break;
            case "result": HandleResult(m); break;
            case "control_request": HandleControl(m); break;
            case "control_response": HandleControlResponse(m); break;
            case "control_cancel_request": {
                string id = J.S(m, "request_id");
                foreach (var b in blocks) { var p = b as RequestBlock; if (p != null && p.RequestId == id) p.Cancel(); }
                UpdateBusyLabel();
                break;
            }
        }
    }

    void HandleSystem(Dictionary<string, object> m) {
        string sub = J.S(m, "subtype");
        if (sub == "init") {
            SetSession(J.S(m, "session_id"));
            Model = J.S(m, "model");
            string pm = J.S(m, "permissionMode");
            if (!string.IsNullOrEmpty(pm)) mode = pm;
            var cmds = J.L(m, "slash_commands");
            if (cmds != null) {
                commands = new List<string>();
                foreach (object c in cmds) if (c is string) commands.Add((string)c);
            }
            UpdateFooter();
        } else if (sub == "compact_boundary") {
            AddBlock(new LineBlock("Conversation compacted"));
            lastTools = null;
        } else if (sub == "bridge_state" && remoteOn) {   // Remote Control's connection: ready, connected, ...
            string st = J.S(m, "state");
            if (!string.IsNullOrEmpty(st)) { remoteState = st; UpdateFooter(); }
        }
    }

    void HandleStream(Dictionary<string, object> ev) {
        if (ev == null) return;
        string t = J.S(ev, "type");
        if (t == "content_block_start") {
            if (J.S(J.D(ev, "content_block"), "type") == "text") { live = null; liveText = null; }
        } else if (t == "content_block_delta") {
            var d = J.D(ev, "delta");
            if (J.S(d, "type") != "text_delta") return;
            string text = J.S(d, "text");
            if (string.IsNullOrEmpty(text)) return;
            if (live == null) {
                live = new AssistantBlock();
                AddBlock(live);
                liveText = new StringBuilder();
                lastTools = null;
            }
            liveText.Append(text);
            liveDirty = true;
            if (!liveTimer.Enabled) liveTimer.Start();
        }
    }

    void FlushLive() {
        if (live != null && liveDirty && liveText != null) { liveDirty = false; live.SetMarkdown(liveText.ToString()); }
        else liveTimer.Stop();
    }

    void HandleAssistant(Dictionary<string, object> msg) {
        var content = J.L(msg, "content");
        if (content == null) return;
        if (history) {   // until claude reports its model (with the first reply), show the one this conversation used
            string model = J.S(msg, "model");
            if (!string.IsNullOrEmpty(model) && !model.StartsWith("<")) Model = model;
        }
        foreach (object o in content) {
            string t = J.S(o, "type");
            if (t == "text") {
                string text = J.S(o, "text") ?? "";
                if (text.Trim().Length == 0) continue;
                if (live != null) { live.SetMarkdown(text); live = null; liveText = null; liveDirty = false; }
                else { var b = new AssistantBlock(); AddBlock(b); b.SetMarkdown(text); }
                lastTools = null;
                textThisTurn = true;
            } else if (t == "tool_use") {
                if (live != null) { FlushLive(); live = null; }
                if (lastTools == null) { lastTools = new ToolGroupBlock(); AddBlock(lastTools); }
                var e = new ToolEntry { Id = J.S(o, "id"), Name = J.S(o, "name") ?? "tool", Input = J.D(o, "input") };
                lastTools.Add(e);
                if (e.Id != null) tools[e.Id] = new KeyValuePair<ToolGroupBlock, ToolEntry>(lastTools, e);
            }
        }
    }

    bool remoteTurn;

    static bool HasText(Dictionary<string, object> msg) {
        object c = J.Get(msg, "content");
        if (c is string) return ((string)c).Trim().Length > 0;
        var list = c as List<object>;
        if (list != null) foreach (object o in list) if (J.S(o, "type") == "text") return true;
        return false;
    }

    void HandleUser(Dictionary<string, object> msg) {
        object c = J.Get(msg, "content");
        if (c is string) { if (history || remoteTurn) AddUserText((string)c); return; }
        var list = c as List<object>;
        if (list == null) return;
        List<ChatImage> images = null;
        if (history) foreach (object o in list) {
            if (J.S(o, "type") != "image") continue;
            var src = J.D(o, "source");
            if (J.S(src, "type") != "base64") continue;
            if (images == null) images = new List<ChatImage>();
            images.Add(ChatImage.FromBase64(J.S(src, "media_type"), J.S(src, "data")));
        }
        foreach (object o in list) {
            string t = J.S(o, "type");
            if (t == "tool_result") {
                string id = J.S(o, "tool_use_id");
                KeyValuePair<ToolGroupBlock, ToolEntry> x;
                if (id != null && tools.TryGetValue(id, out x)) {
                    x.Value.Done = true;
                    x.Value.Error = J.B(o, "is_error");
                    x.Value.Result = ToolText.ResultText(J.Get(o, "content"));
                    if (!x.Key.IsDisposed) x.Key.Refresh2();
                }
            } else if (t == "text" && (history || remoteTurn)) {
                if (AddUserText(J.S(o, "text"), images)) images = null;
            }
        }
        if (images != null) { AddBlock(new UserBlock("", images)); lastTools = null; }
    }

    static readonly Regex BashRx = new Regex(@"<bash-(input|stdout|stderr)>(.*?)</bash-\1>", RegexOptions.Singleline);

    // "!" commands in a transcript: <bash-input> opens a block, <bash-stdout> / <bash-stderr> fill the last one
    // (the terminal writes them as two messages, Agent Tabs as one).
    void AddShellHistory(string text) {
        string pendingOut = null;
        foreach (Match m in BashRx.Matches(text)) {
            string kind = m.Groups[1].Value, body = m.Groups[2].Value;
            if (kind == "input") {
                lastShell = new BashBlock(body.Trim(), false);
                AddBlock(lastShell);
                lastTools = null;
                Remember("!" + body.Trim());
            } else if (lastShell != null) {
                if (kind == "stdout") pendingOut = body;
                else { lastShell.SetOutput(pendingOut, body); pendingOut = null; }
            }
        }
        if (pendingOut != null && lastShell != null) lastShell.SetOutput(pendingOut, null);
    }

    static readonly Regex CommandRx = new Regex(@"<command-name>(.*?)</command-name>", RegexOptions.Singleline);
    static readonly Regex ArgsRx = new Regex(@"<command-args>(.*?)</command-args>", RegexOptions.Singleline);

    void AddUserText(string text) { AddUserText(text, null); }

    // Shows a message from the transcript; false when it was internal and skipped (its images then aren't used).
    bool AddUserText(string text, List<ChatImage> images) {
        if (string.IsNullOrEmpty(text)) return false;
        string t = text.TrimStart();
        if (t.StartsWith("<bash-input>") || t.StartsWith("<bash-stdout>") || t.StartsWith("<bash-stderr>")) { AddShellHistory(t); return false; }
        if (t.StartsWith("<command-name>") || t.StartsWith("<command-message>")) {
            Match m = CommandRx.Match(t);
            if (!m.Success) return false;
            string name = m.Groups[1].Value.Trim();
            if (!name.StartsWith("/")) name = "/" + name;
            Match a = ArgsRx.Match(t);
            text = name + (a.Success && a.Groups[1].Value.Trim().Length > 0 ? " " + a.Groups[1].Value.Trim() : "");
        } else if (t.StartsWith("<") || t.StartsWith("Caveat:") || t.StartsWith("[Request interrupted")) return false;
        Remember(text);
        AddBlock(new UserBlock(text, images));
        lastTools = null;
        return true;
    }

    void HandleResult(Dictionary<string, object> m) {
        pending = Math.Max(0, pending - 1);
        SetSession(J.S(m, "session_id"));
        FlushLive();
        string sub = J.S(m, "subtype") ?? "success";
        string res = J.S(m, "result");
        bool err = J.B(m, "is_error") || sub != "success";
        if (interrupted) {
            AddBlock(new LineBlock("Interrupted"));
            interrupted = false;
        } else if (err) {
            var sb = new StringBuilder(res ?? "");
            var errs = J.L(m, "errors");
            if (errs != null) foreach (object e in errs) sb.Append('\n').Append(e as string ?? J.Write(e));
            string body = sb.ToString().Trim();
            AddNotice("Claude ran into a problem", body.Length > 0 ? body : sub, true);
        } else if (!textThisTurn && !string.IsNullOrEmpty(res) && res.Trim().Length > 0) {
            var b = new AssistantBlock();   // e.g. the output of a slash command
            AddBlock(b);
            b.SetMarkdown(res);
        }
        textThisTurn = false;
        live = null;
        lastTools = null;
        if (pending == 0) SetBusy(false);
    }

    void HandleControl(Dictionary<string, object> m) {
        string rid = J.S(m, "request_id");
        var req = J.D(m, "request");
        if (J.S(req, "subtype") == "can_use_tool" && J.S(req, "tool_name") == "AskUserQuestion") {
            var q = new QuestionBlock(rid, J.D(req, "input") ?? new Dictionary<string, object>());
            q.Answered += (s, e) => RespondQuestion(q, e.Answers);
            AddBlock(q);
            lastTools = null;
            followTail = true;
            UpdateBusyLabel();
            return;
        }
        if (J.S(req, "subtype") == "can_use_tool") {
            var p = new PermissionBlock(rid, J.S(req, "tool_name"), J.S(req, "display_name"), J.D(req, "input"),
                                        J.L(req, "permission_suggestions"), J.S(req, "description"));
            p.Decided += (s, e) => Respond(p, e.Choice);
            AddBlock(p);
            lastTools = null;
            followTail = true;
            UpdateBusyLabel();
            return;
        }
        claude.Send(J.Write(J.Obj("type", "control_response", "response",
            J.Obj("subtype", "error", "request_id", rid, "error", "Agent Tabs doesn't handle this request"))));
    }

    void Respond(PermissionBlock p, string choice) {
        Dictionary<string, object> r;
        if (choice == "deny") r = J.Obj("behavior", "deny", "message", "The user said no.");
        else {
            r = J.Obj("behavior", "allow", "updatedInput", (object)p.Input ?? new Dictionary<string, object>());
            if (choice == "always" && p.Suggestions != null) {
                r["updatedPermissions"] = p.Suggestions;
                foreach (object s in p.Suggestions)
                    if (J.S(s, "type") == "setMode" && J.S(s, "mode") != null) { mode = J.S(s, "mode"); UpdateFooter(); }
            }
            if (p.Tool == "ExitPlanMode" && mode == "plan") { mode = "default"; UpdateFooter(); }
        }
        claude.Send(J.Write(J.Obj("type", "control_response", "response", J.Obj("subtype", "success", "request_id", p.RequestId, "response", r))));
        UpdateBusyLabel();
        input.Focus();
    }

    void RespondQuestion(QuestionBlock q, Dictionary<string, object> answers) {
        Dictionary<string, object> r;
        if (answers == null) r = J.Obj("behavior", "deny", "message", "The user chose not to answer these questions.");
        else {
            var updated = new Dictionary<string, object>(q.Input);
            updated["answers"] = answers;
            r = J.Obj("behavior", "allow", "updatedInput", updated);
        }
        claude.Send(J.Write(J.Obj("type", "control_response", "response", J.Obj("subtype", "success", "request_id", q.RequestId, "response", r))));
        UpdateBusyLabel();
        input.Focus();
    }

    void SetSession(string id) {
        if (string.IsNullOrEmpty(id) || id == SessionId) return;
        SessionId = id;
        if (SessionChanged != null) SessionChanged(this, EventArgs.Empty);
    }

    // ---- blocks and layout
    void AddBlock(ChatBlock b) {
        b.HeightChanged += (s, e) => QueueReflow();
        blocks.Add(b);
        column.Controls.Add(b);
        if (blocks.Count > MaxBlocks) {   // keep the window count (and the scroll height) in check
            var old = blocks[0];
            blocks.RemoveAt(0);
            old.Dispose();
        }
        QueueReflow();
    }

    void AddNotice(string title, string text, bool error) {
        AddBlock(new NoticeBlock(title, text, error));
        lastTools = null;
        followTail = true;
    }

    void SetBusy(bool on) {
        if (on && busyBlock == null) {
            busyBlock = new BusyBlock();
            column.Controls.Add(busyBlock);
            busyBlock.Begin();
            UpdateBusyLabel();
        } else if (!on && busyBlock != null) {
            busyBlock.End();
            busyBlock.Dispose();
            busyBlock = null;
        }
        if (busy != on) {
            busy = on;
            if (BusyChanged != null) BusyChanged(this, EventArgs.Empty);
        }
        UpdateComposer();
        QueueReflow();
    }

    void UpdateBusyLabel() {
        if (busyBlock == null) return;
        bool waiting = false;
        foreach (var b in blocks) { var p = b as RequestBlock; if (p != null && p.Pending) waiting = true; }
        busyBlock.Label = waiting ? "Waiting for your answer" : "Thinking";
        busyBlock.Invalidate();
    }

    void QueueReflow() {
        if (reflowQueued) return;
        if (!IsHandleCreated) { Reflow(); return; }
        reflowQueued = true;
        BeginInvoke(new Action(Reflow));
    }

    bool AtEnd() { return -scroller.AutoScrollPosition.Y + scroller.ClientSize.Height >= column.Height - 40; }

    public void Reflow() {
        reflowQueued = false;
        if (IsDisposed) return;
        int w = scroller.ClientSize.Width;
        if (w <= 0) return;
        int cw = Math.Max(100, Math.Min(728, w - 56));
        bool stick = followTail;
        int y = 28;
        column.SuspendLayout();
        var all = new List<ChatBlock>(blocks);
        if (busyBlock != null) all.Add(busyBlock);
        for (int i = 0; i < all.Count; i++) {
            var b = all[i];
            if (i > 0) y += b.TopGap;
            if (b.Width != cw) b.Width = cw;
            int h = b.Arrange(cw);
            b.SetBounds(0, y, cw, h);
            y += h;
        }
        y += 28;
        column.ResumeLayout(false);
        column.SetBounds(Math.Max(0, (w - cw) / 2), scroller.AutoScrollPosition.Y, cw, Math.Max(y, scroller.ClientSize.Height));
        if (stick) scroller.AutoScrollPosition = new Point(0, column.Height);
    }

    protected override void OnLayout(LayoutEventArgs e) { base.OnLayout(e); LayoutBottom(); }

    void LayoutBottom() {
        int w = bottom.ClientSize.Width;
        if (w <= 0) return;
        int cw = Math.Max(140, Math.Min(768, w - 32));
        int x = Math.Max(0, (w - cw) / 2);
        int textW = cw - 18 - 52;
        int lineH = input.Font.Height;
        string probe = input.Text.Length == 0 ? "x" : (input.Text.EndsWith("\n") ? input.Text + "x" : input.Text);
        int need = TextRenderer.MeasureText(probe, input.Font, new Size(textW, int.MaxValue),
            TextFormatFlags.WordBreak | TextFormatFlags.TextBoxControl | TextFormatFlags.NoPrefix).Height;
        int maxH = lineH * 10;
        int th = Math.Max(lineH, Math.Min(maxH, need));
        var bars = need > maxH ? ScrollBars.Vertical : ScrollBars.None;
        if (input.ScrollBars != bars) input.ScrollBars = bars;
        int stripH = attach.Items.Count > 0 ? attach.Layout2(cw - 28) + 6 : 0;
        attach.Visible = stripH > 0;
        if (stripH > 0) attach.SetBounds(14, 14, cw - 28, stripH - 6);
        int ch = Math.Max(58, th + 34) + stripH;
        composer.SetBounds(x, 2, cw, ch);
        input.SetBounds(18, 17 + stripH, textW, th);
        send.SetBounds(cw - 45, ch - 45, 32, 32);
        int fy = composer.Bottom + 7;
        modeLabel.Location = new Point(x + cw - modeLabel.Width - 8, fy);
        modelLabel.Location = new Point(modeLabel.Left - modelLabel.Width - 12, fy);
        int left = modelLabel.Left;
        if (remoteLabel.Visible) { remoteLabel.Location = new Point(modelLabel.Left - remoteLabel.Width - 12, fy); left = remoteLabel.Left; }
        status.SetBounds(x + 8, fy, Math.Max(10, left - x - 20), modeLabel.Height);
        int bh = fy + modeLabel.Height + 10;
        if (bottom.Height != bh) bottom.Height = bh;
        PlaceSlash();
    }

    void UpdateComposer() {
        send.Active = input.Text.Trim().Length > 0 || attach.Items.Count > 0;
        send.Stop = (busy || shellRun != null) && !send.Active;
        bool sh = input.Text.TrimStart().StartsWith("!");
        if (composer.Shell != sh) { composer.Shell = sh; composer.Invalidate(); }
        send.Invalidate();
        LayoutBottom();
    }

    public static string PrettyModel(string id) {
        if (string.IsNullOrEmpty(id)) return "Claude";
        string s = id;
        string suffix = "";
        int br = s.IndexOf('[');
        if (br > 0) { suffix = " " + s.Substring(br); s = s.Substring(0, br); }
        if (s.StartsWith("claude-")) s = s.Substring(7);
        var parts = new List<string>();
        foreach (string p in s.Split('-')) if (!(p.Length == 8 && Regex.IsMatch(p, "^[0-9]+$"))) parts.Add(p);
        if (parts.Count == 0) return id;
        string name = parts[0].Length > 0 ? char.ToUpper(parts[0][0]) + parts[0].Substring(1) : parts[0];
        parts.RemoveAt(0);
        return (name + (parts.Count > 0 ? " " + string.Join(".", parts.ToArray()) : "")) + suffix;
    }

    void UpdateFooter() {
        remoteLabel.Visible = remoteOn || RemoteName != null;
        if (remoteLabel.Visible) {
            string st = remoteOn ? (remoteState ?? "starting") : "off";
            remoteLabel.Text = "\u25CF Remote" + (st == "connected" || st == "ready" ? "" : st == "off" ? " off" : st == "failed" ? " failed" : "\u2026");
            remoteLabel.ForeColor = st == "connected" ? Color.FromArgb(110, 200, 125) : st == "failed" || st == "disconnected" ? ChatColors.Danger : ChatColors.Muted;
        }
        modelLabel.Text = (Model == null ? "Model" : PrettyModel(Model)) + "  \u25BE";
        string label = mode;
        foreach (var m in Modes) if (m[0] == mode) label = m[1];
        modeLabel.Text = label + "  \u25BE";
        LayoutBottom();
    }

    void ShowModeMenu() {
        var menu = new ContextMenuStrip();
        menu.ShowImageMargin = false;
        foreach (var m in Modes) {
            var item = new ToolStripMenuItem(m[1]);
            item.ForeColor = ChatColors.Text;
            item.Checked = m[0] == mode;
            if (item.Checked) item.Font = ChatFonts.Bold;
            string id = m[0];
            item.Click += (s, e) => SetMode(id);
            menu.Items.Add(item);
        }
        menu.Closed += (s, e) => BeginInvoke(new Action(menu.Dispose));
        menu.Show(modeLabel, new Point(0, 0), ToolStripDropDownDirection.AboveRight);
    }

    // The models menu: the main ones, then older ones under "More models"; each with its description.
    void ShowModelMenu() {
        var list = knownModels ?? new List<string[]>(FallbackModels);
        string cur = ModelChoice;
        if (cur == null) {   // not picked here: the entry that resolves to the running model, else the default
            cur = "default";
            if (Model != null) foreach (var m in list) if (m[3].Length > 0 && Model.StartsWith(m[3])) { cur = m[0]; break; }
        }
        var menu = new ContextMenuStrip();
        menu.ShowImageMargin = false;
        var more = new ToolStripMenuItem("More models");
        more.ForeColor = ChatColors.Text;
        ((ToolStripDropDownMenu)more.DropDown).ShowImageMargin = false;
        foreach (var m in list) {
            var item = new ToolStripMenuItem(m[1]);
            item.ForeColor = ChatColors.Text;
            if (m[2].Length > 0) item.ShortcutKeyDisplayString = m[2];
            item.Checked = m[0] == cur;
            if (item.Checked) item.Font = ChatFonts.Bold;
            string value = m[0], resolved = m[3];
            item.Click += (s, e) => SetModel(value, resolved);
            if (m[4].Length > 0) more.DropDownItems.Add(item); else menu.Items.Add(item);
        }
        if (more.DropDownItems.Count > 0) { menu.Items.Add(new ToolStripSeparator()); menu.Items.Add(more); }
        menu.Closed += (s, e) => BeginInvoke(new Action(menu.Dispose));
        menu.Show(modelLabel, new Point(0, 0), ToolStripDropDownDirection.AboveRight);
    }

    // ---- Remote Control
    void EnableRemote() {
        remoteOn = true;
        if (remoteName == null) remoteName = "";
        remoteState = "starting";
        UpdateFooter();
        if (!claude.Running) return;   // on when claude next starts
        var req = J.Obj("enabled", true);
        if (remoteName.Length > 0) req["name"] = remoteName;
        SendControl("remote_control", req, (r, error) => {
            if (!remoteOn) return;
            if (error != null) {
                remoteState = "failed";
                AddNotice("Remote Control didn't start", error, true);
            } else {
                remoteUrl = J.S(r, "session_url");
                if (remoteState == "starting") remoteState = "ready";
            }
            UpdateFooter();
        });
    }

    void DisableRemote() {
        remoteOn = false;
        remoteState = null; remoteUrl = null;
        if (claude.Running) SendControl("remote_control", J.Obj("enabled", false));
        UpdateFooter();
    }

    void ShowRemoteMenu() {
        var menu = new ContextMenuStrip();
        menu.ShowImageMargin = false;
        Action<string, bool, Action> add = (text, enabled, act) => {
            var item = new ToolStripMenuItem(text);
            item.ForeColor = ChatColors.Text;
            item.Enabled = enabled;
            item.Click += (s, e) => act();
            menu.Items.Add(item);
        };
        if (remoteOn) {
            string url = remoteUrl;
            add("Open in the browser", url != null, () => { try { Process.Start(url); } catch (Exception) { } });
            add("Copy link", url != null, () => { try { Clipboard.SetText(url); } catch (Exception) { } });
            menu.Items.Add(new ToolStripSeparator());
            add("Turn off Remote Control", true, DisableRemote);
        } else add("Turn on Remote Control", true, EnableRemote);
        menu.Closed += (s, e) => BeginInvoke(new Action(menu.Dispose));
        menu.Show(remoteLabel, new Point(0, 0), ToolStripDropDownDirection.AboveRight);
    }

    void SetModel(string value, string resolved) {
        ModelChoice = value;
        if (claude.Running) {
            SendControl("set_model", J.Obj("model", value), (r, error) => {
                if (error != null) { AddNotice("Couldn't switch the model", error, true); return; }
                string now = J.S(r, "model");
                Model = string.IsNullOrEmpty(now) ? (string.IsNullOrEmpty(resolved) ? value : resolved) : now;
                UpdateFooter();
            });
        } else {
            Model = string.IsNullOrEmpty(resolved) ? value : resolved;   // used when claude next starts
            UpdateFooter();
        }
        input.Focus();
    }

    void SetMode(string id) {
        string before = mode;
        mode = id;
        if (claude.Running) SendControl("set_permission_mode", J.Obj("mode", id), (r, error) => {
            if (error == null) return;
            if (mode == id) { mode = before; UpdateFooter(); }
            AddNotice("Couldn't switch to " + ModeName(id), error, true);
        });
        UpdateFooter();
        input.Focus();
    }

    static string ModeName(string id) {
        foreach (var m in Modes) if (m[0] == id) return m[1];
        return id;
    }

    // Shift+Tab: the next permission mode, in the menu's order.
    void CycleMode() {
        int i = 0;
        for (int k = 0; k < Modes.Length; k++) if (Modes[k][0] == mode) i = k;
        SetMode(Modes[(i + 1) % Modes.Length][0]);
    }

    // ---- message history (Up / Down)
    void Remember(string text) {
        text = (text ?? "").Trim();
        if (text.Length == 0) return;
        if (sent.Count > 0 && sent[sent.Count - 1] == text) return;
        sent.Add(text);
        if (sent.Count > MaxSent) sent.RemoveAt(0);
    }

    void ShowRecalled(string text) {
        recalling = true;
        try { input.Text = text; } finally { recalling = false; }
        input.SelectionStart = input.TextLength;
        input.ScrollToCaret();
    }

    // Up on the first line goes back through what was sent, Down on the last line comes forward again.
    bool Recall(bool older) {
        int line = input.GetLineFromCharIndex(input.SelectionStart);
        if (older) {
            if (line != 0 || browse >= sent.Count - 1) return false;
            if (browse == -1) draft = input.Text;
            browse++;
            ShowRecalled(sent[sent.Count - 1 - browse]);
        } else {
            if (browse == -1 || line != input.GetLineFromCharIndex(input.TextLength)) return false;
            browse--;
            ShowRecalled(browse == -1 ? draft : sent[sent.Count - 1 - browse]);
        }
        return true;
    }

    // ---- input
    void SendOrStop() {
        if (input.Text.Trim().Length > 0 || attach.Items.Count > 0) Submit();
        else if (shellRun != null) shellRun.Stop();
        else if (busy) Interrupt();
        input.Focus();
    }

    void Submit() {
        string text = input.Text;
        if (text.Trim().Length == 0 && attach.Items.Count == 0) return;
        if (text.TrimStart().StartsWith("!")) {
            string cmd = text.TrimStart().Substring(1).Trim();
            if (cmd.Length == 0) return;
            if (shellRun != null) { AddNotice("A command is still running", "Wait for it to finish, or stop it with Esc.", true); return; }
            Remember(text);
            browse = -1; draft = "";
            input.Clear();
            slash.Visible = false;
            RunShell(cmd);
            return;
        }
        Remember(text);
        browse = -1; draft = "";
        input.Clear();
        slash.Visible = false;
        SendText(text, attach.Take());
    }

    // Runs a ! command in the project folder; when it ends, it's kept for the next message to Claude.
    void RunShell(string cmd) {
        var b = new BashBlock(cmd, true);
        shellRun = b;
        b.Finished += (s, e) => {
            if (shellRun == b) shellRun = null;
            shellContext.Add(b.Context());
            UpdateComposer();
        };
        AddBlock(b);
        lastTools = null;
        followTail = true;
        b.Start(dir);
        UpdateComposer();
    }

    const int MaxAttachments = 10;

    // Ctrl+V and friends: takes images (or image files) from the clipboard. Text is left to the TextBox.
    bool PasteImages() {
        IDataObject d;
        try { d = Clipboard.GetDataObject(); } catch (Exception) { return false; }
        if (d == null) return false;
        var found = new List<ChatImage>();
        try {
            if (d.GetDataPresent(DataFormats.FileDrop)) {
                var files = d.GetData(DataFormats.FileDrop) as string[];
                if (files != null) foreach (string f in files) if (ChatImage.IsImageFile(f)) Collect(found, ChatImage.FromFile(f), Path.GetFileName(f));
                if (found.Count == 0) return false;
            } else if (d.GetDataPresent(DataFormats.UnicodeText) || d.GetDataPresent(DataFormats.Text)) {
                return false;   // e.g. Word or Excel put a picture of the text there too
            } else if (d.GetDataPresent("PNG")) {
                var ms = d.GetData("PNG") as MemoryStream;
                if (ms != null) Collect(found, ChatImage.FromBytes(ms.ToArray(), "image/png"), "the pasted image");
            }
            if (found.Count == 0 && Clipboard.ContainsImage()) {
                using (Image img = Clipboard.GetImage()) if (img != null) Collect(found, ChatImage.FromImage(img), "the pasted image");
            }
        } catch (Exception) { }
        if (found.Count == 0) return false;
        AddAttachments(found);
        return true;
    }

    void Collect(List<ChatImage> into, ChatImage img, string name) {
        if (img != null) into.Add(img);
        else AddNotice("Couldn't attach an image", "Agent Tabs couldn't read " + name + ".", true);
    }

    void AddAttachments(List<ChatImage> list) {
        int dropped = 0;
        foreach (var im in list) {
            if (attach.Items.Count >= MaxAttachments) { im.Dispose(); dropped++; continue; }
            attach.Add(im);
        }
        if (dropped > 0) AddNotice("Too many images", "A message can carry up to " + MaxAttachments + " images.", true);
        input.Focus();
    }

    static List<string> DroppedImages(IDataObject d) {
        var list = new List<string>();
        if (d == null || !d.GetDataPresent(DataFormats.FileDrop)) return list;
        var files = d.GetData(DataFormats.FileDrop) as string[];
        if (files != null) foreach (string f in files) if (ChatImage.IsImageFile(f)) list.Add(f);
        return list;
    }

    void OnDragEnter(object sender, DragEventArgs e) {
        e.Effect = DroppedImages(e.Data).Count > 0 ? DragDropEffects.Copy : DragDropEffects.None;
    }

    void OnDragDrop(object sender, DragEventArgs e) {
        var found = new List<ChatImage>();
        foreach (string f in DroppedImages(e.Data)) Collect(found, ChatImage.FromFile(f), Path.GetFileName(f));
        if (found.Count > 0) AddAttachments(found);
    }

    void InputKeyDown(object sender, KeyEventArgs e) {
        if (slash.Visible) {
            if (e.KeyCode == Keys.Down || e.KeyCode == Keys.Up) {
                int i = slash.SelectedIndex + (e.KeyCode == Keys.Down ? 1 : -1);
                slash.SelectedIndex = Math.Max(0, Math.Min(slash.Items.Count - 1, i));
                e.SuppressKeyPress = true; e.Handled = true; return;
            }
            if ((e.KeyCode == Keys.Tab || e.KeyCode == Keys.Enter) && !e.Shift && slash.SelectedIndex >= 0) {
                CompleteSlash(e.KeyCode == Keys.Enter);
                e.SuppressKeyPress = true; e.Handled = true; return;
            }
            if (e.KeyCode == Keys.Escape) { slash.Visible = false; e.SuppressKeyPress = true; return; }
        }
        if ((e.Control && !e.Alt && e.KeyCode == Keys.V) || (e.Shift && e.KeyCode == Keys.Insert)) {
            if (PasteImages()) { e.SuppressKeyPress = true; e.Handled = true; return; }
        }
        if (e.KeyCode == Keys.Tab && e.Shift && !e.Control && !e.Alt) { e.SuppressKeyPress = true; e.Handled = true; CycleMode(); return; }
        if ((e.KeyCode == Keys.Up || e.KeyCode == Keys.Down) && !e.Shift && !e.Control && !e.Alt && Recall(e.KeyCode == Keys.Up)) {
            e.SuppressKeyPress = true; e.Handled = true; return;
        }
        if (e.KeyCode == Keys.Enter && !e.Shift && !e.Control && !e.Alt) { e.SuppressKeyPress = true; e.Handled = true; Submit(); return; }
        if (e.KeyCode == Keys.Escape && shellRun != null) { e.SuppressKeyPress = true; shellRun.Stop(); return; }
        if (e.KeyCode == Keys.Escape && busy) { e.SuppressKeyPress = true; Interrupt(); }
        if (e.Control && e.KeyCode == Keys.A) { input.SelectAll(); e.SuppressKeyPress = true; }
    }

    void UpdateSlash() {
        if (recalling) { slash.Visible = false; return; }   // a recalled /command: Up / Down keep browsing
        if (UpdateFiles()) return;
        fileMode = false;
        string t = input.Text;
        if (!t.StartsWith("/") || t.IndexOfAny(new[] { ' ', '\n', '\r' }) >= 0 || !input.Focused) { slash.Visible = false; return; }
        string q = t.Substring(1).ToLowerInvariant();
        var hits = new List<string>();
        foreach (string c in commands) if (c.ToLowerInvariant().StartsWith(q)) hits.Add(c);
        foreach (string c in commands) if (!hits.Contains(c) && c.ToLowerInvariant().Contains(q)) hits.Add(c);
        if (hits.Count == 0 || (hits.Count == 1 && hits[0] == q)) { slash.Visible = false; return; }
        slash.BeginUpdate();
        slash.Items.Clear();
        for (int i = 0; i < hits.Count && i < 8; i++) slash.Items.Add(hits[i]);
        slash.SelectedIndex = 0;
        slash.EndUpdate();
        PlaceSlash();
        slash.Visible = true;
        slash.BringToFront();
    }

    // An @ mention being typed at the caret: lists matching files and folders. False when there's none.
    bool UpdateFiles() {
        string t = input.Text;
        int caret = Math.Min(input.SelectionStart, t.Length);
        int st = caret;
        while (st > 0 && !char.IsWhiteSpace(t[st - 1])) st--;
        if (caret <= st || t[st] != '@' || dir == null || t.TrimStart().StartsWith("!") || !input.Focused) return false;
        string q = t.Substring(st + 1, caret - st - 1).Trim('"');
        var paths = FileIndex.Get(dir, () => { try { BeginInvoke(new Action(UpdateSlash)); } catch (Exception) { } });
        fileMode = true;
        fileStart = st;
        if (paths == null) { slash.Visible = false; return true; }   // shown once the folder is indexed
        var hits = FileIndex.Find(paths, q, 8);
        if (hits.Count == 0 || (hits.Count == 1 && hits[0] == q)) { slash.Visible = false; return true; }
        slash.BeginUpdate();
        slash.Items.Clear();
        foreach (string h in hits) slash.Items.Add(h);
        slash.SelectedIndex = 0;
        slash.EndUpdate();
        PlaceSlash();
        slash.Visible = true;
        slash.BringToFront();
        return true;
    }

    void CompleteFile() {
        string pick = (string)slash.SelectedItem;
        string t = input.Text;
        int end = fileStart;
        while (end < t.Length && !char.IsWhiteSpace(t[end])) end++;
        bool folder = pick.EndsWith("/");
        string ins = "@" + (pick.IndexOf(' ') >= 0 ? "\"" + pick + "\"" : pick) + (folder ? "" : " ");
        input.Text = t.Substring(0, fileStart) + ins + t.Substring(end);
        input.SelectionStart = fileStart + ins.Length - (folder && pick.IndexOf(' ') >= 0 ? 1 : 0);
        if (folder) UpdateSlash(); else slash.Visible = false;   // a folder: carry on into it
    }

    void PlaceSlash() {
        int h = slash.Items.Count * slash.ItemHeight + 2;
        int w = Math.Min(composer.Width, fileMode ? 560 : 420);
        slash.SetBounds(bottom.Left + composer.Left, bottom.Top + composer.Top - h - 6, w, h);
    }

    void CompleteSlash(bool andSend) {
        if (slash.SelectedIndex < 0) return;
        if (fileMode) { CompleteFile(); return; }   // Enter completes a file, it doesn't send
        string cmd = "/" + slash.SelectedItem;
        slash.Visible = false;
        if (andSend) { input.Clear(); Remember(cmd); browse = -1; draft = ""; SendText(cmd); return; }
        input.Text = cmd + " ";
        input.SelectionStart = input.TextLength;
    }

    void DrawSlashItem(object sender, DrawItemEventArgs e) {
        if (e.Index < 0) return;
        bool sel = (e.State & DrawItemState.Selected) != 0;
        using (var b = new SolidBrush(sel ? ChatColors.Hover : ChatColors.Box)) e.Graphics.FillRectangle(b, e.Bounds);
        var r = new Rectangle(e.Bounds.X + 12, e.Bounds.Y, e.Bounds.Width - 16, e.Bounds.Height);
        string item = (string)slash.Items[e.Index];
        TextRenderer.DrawText(e.Graphics, fileMode ? item : "/" + item, ChatFonts.Body, r, sel ? ChatColors.Bright : ChatColors.Text,
            TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine |
            (fileMode ? TextFormatFlags.PathEllipsis : TextFormatFlags.EndEllipsis));
    }

    protected override void Dispose(bool disposing) {
        if (disposing) {
            Kill();
            liveTimer.Dispose();
        }
        base.Dispose(disposing);
    }
}
'@

$AppDir     = Join-Path $env:APPDATA 'AgentTabs'
$ConfigPath = Join-Path $AppDir 'config.json'

# The app was called Claude Launcher before; carry its settings over on first run under the new name.
$OldConfig = Join-Path $env:APPDATA 'ClaudeLauncher\config.json'
if (-not (Test-Path -LiteralPath $ConfigPath) -and (Test-Path -LiteralPath $OldConfig)) {
    try {
        New-Item -ItemType Directory -Path $AppDir -Force | Out-Null
        Copy-Item -LiteralPath $OldConfig -Destination $ConfigPath
    } catch { }
}
$WindowName = 'ClaudeProjects'   # all tabs go into this named Windows Terminal window
$MaxPanes   = 8                  # per tab

# ---------------------------------------------------------------- config
function Load-Config {
    $cfg = @{ roots = @(); projects = @(); hidden = @(); recent = @(); continue = $false; external = $false; remote = $true; glass = $false; autorun = $false
              chat = $true; reopen = $true; window = $null; session = $null; sidebar = $null }
    if (Test-Path -LiteralPath $ConfigPath) {
        try {
            $j = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
            if ($j.roots)    { $cfg.roots    = @($j.roots) }
            if ($j.projects) { $cfg.projects = @($j.projects) }
            if ($j.hidden)   { $cfg.hidden   = @($j.hidden) }
            if ($j.recent)   { $cfg.recent   = @($j.recent) }
            if ($j.continue) { $cfg.continue = [bool]$j.continue }
            if ($j.external) { $cfg.external = [bool]$j.external }
            if ($j.remote)   { $cfg.remote   = [bool]$j.remote }
            if ($j.glass)    { $cfg.glass    = [bool]$j.glass }
            if ($j.autorun)  { $cfg.autorun  = [bool]$j.autorun }
            if ($null -ne $j.reopen) { $cfg.reopen = [bool]$j.reopen }   # on unless turned off
            if ($null -ne $j.chat)   { $cfg.chat   = [bool]$j.chat }
            if ($j.window)   { $cfg.window   = $j.window }
            if ($j.session)  { $cfg.session  = $j.session }
            if ($j.sidebar)  { $cfg.sidebar  = $j.sidebar }
        } catch {
            # unreadable: set it aside (the next save would overwrite it) and start with defaults
            $bad = "$ConfigPath.bad-$(Get-Date -Format yyyyMMdd-HHmmss)"
            try { Move-Item -LiteralPath $ConfigPath -Destination $bad -Force } catch { }
            $script:ConfigWarning = "Settings file was unreadable and has been set aside as $(Split-Path $bad -Leaf) - starting with defaults."
        }
    }
    return $cfg
}

function Save-Config {
    if (-not (Test-Path -LiteralPath $AppDir)) { New-Item -ItemType Directory -Path $AppDir | Out-Null }
    $script:Config.continue = $chkContinue.Checked
    $script:Config.external = $chkExternal.Checked
    $script:Config.remote   = $chkRemote.Checked
    $script:Config.glass    = $chkGlass.Checked
    $script:Config.autorun  = $chkRun.Checked
    $script:Config.reopen   = $chkReopen.Checked
    $script:Config.chat     = $chkChat.Checked
    $script:Config.sidebar  = @{ width = $sideBar.Width; hidden = -not $sideBar.Visible; view = $script:SideView }
    [pscustomobject]@{
        roots    = @($script:Config.roots)
        projects = @($script:Config.projects)
        hidden   = @($script:Config.hidden)
        recent   = @($script:Config.recent)
        continue = [bool]$script:Config.continue
        external = [bool]$script:Config.external
        remote   = [bool]$script:Config.remote
        glass    = [bool]$script:Config.glass
        autorun  = [bool]$script:Config.autorun
        reopen   = [bool]$script:Config.reopen
        chat     = [bool]$script:Config.chat
        window   = $script:Config.window
        session  = $script:Config.session
        sidebar  = $script:Config.sidebar
    } | ConvertTo-Json -Depth 40 | Set-Content -LiteralPath "$ConfigPath.tmp" -Encoding UTF8   # deep enough for nested split layouts
    # swap the finished file in, so a crash mid-write can't leave a truncated config
    if (Test-Path -LiteralPath $ConfigPath) { [System.IO.File]::Replace("$ConfigPath.tmp", $ConfigPath, [NullString]::Value) }   # no backup copy
    else { Move-Item -LiteralPath "$ConfigPath.tmp" -Destination $ConfigPath }
}

# ---------------------------------------------------------------- start with Windows
# Kept in the per-user Run key (not in config.json), so the switch always shows what Windows will really do.
$RunKey  = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$RunName = 'Agent Tabs'

# The exe passes its own path in AGENTTABS_EXE; run from source, start the script the way AgentTabs.vbs does.
function Get-StartupCommand {
    if ($env:AGENTTABS_EXE -and (Test-Path -LiteralPath $env:AGENTTABS_EXE)) { return "`"$env:AGENTTABS_EXE`"" }
    $sys = [Environment]::SystemDirectory
    return "`"$sys\conhost.exe`" --headless `"$sys\WindowsPowerShell\v1.0\powershell.exe`" -NoProfile " +
           "-ExecutionPolicy Bypass -WindowStyle Hidden -STA -File `"$($script:ScriptPath)`""
}

function Get-StartWithWindows {
    $v = Get-ItemProperty -LiteralPath $RunKey -Name $RunName -ErrorAction SilentlyContinue
    if ($v) { return [string]$v.$RunName }
    return $null
}

function Set-StartWithWindows([bool]$on) {
    if ($on) { New-ItemProperty -LiteralPath $RunKey -Name $RunName -Value (Get-StartupCommand) -PropertyType String -Force | Out-Null }
    else     { Remove-ItemProperty -LiteralPath $RunKey -Name $RunName -ErrorAction SilentlyContinue }
}

$script:Config = Load-Config

# ---------------------------------------------------------------- projects
function Get-Projects {
    $list = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    foreach ($p in $script:Config.projects) {
        if (Test-Path -LiteralPath $p -PathType Container) {
            if (-not $seen.ContainsKey($p)) {
                $seen[$p] = 1
                $list.Add([pscustomobject]@{ Name = (Split-Path $p -Leaf); Path = $p; Source = 'Pinned' })
            }
        }
    }
    foreach ($r in $script:Config.roots) {
        if (-not (Test-Path -LiteralPath $r -PathType Container)) { continue }
        Get-ChildItem -LiteralPath $r -Directory -ErrorAction SilentlyContinue |
            Where-Object { -not $_.Name.StartsWith('.') } |
            ForEach-Object {
                $full = $_.FullName
                if ($seen.ContainsKey($full) -or ($script:Config.hidden -contains $full)) { return }
                $seen[$full] = 1
                $list.Add([pscustomobject]@{ Name = $_.Name; Path = $full; Source = (Split-Path $r -Leaf) })
            }
    }
    return (Sort-Projects $list)
}

# The most recently opened projects come first (newest at the top), then the rest by name.
$RecentTop = 5
function Sort-Projects($list) {
    $rank = @{}
    foreach ($r in @($script:Config.recent | Select-Object -First $RecentTop)) { $rank[$r] = $rank.Count }
    $script:RecentRank = $rank
    $top  = @($list | Where-Object { $rank.ContainsKey($_.Path) } | Sort-Object { $rank[$_.Path] })
    $rest = @($list | Where-Object { -not $rank.ContainsKey($_.Path) } | Sort-Object Name)
    return @($top) + @($rest)
}

function Note-Recent($proj) {
    if ($script:Restoring) { return }   # reopening last session's tabs isn't a fresh use
    $script:Config.recent = @(@($proj.Path) + @($script:Config.recent | Where-Object { $_ -ne $proj.Path }) | Select-Object -First 20)
    $script:RecentDirty = $true
    $script:SavePending = $true   # Update-Sessions saves once, rather than once per pane of a grid
}

# Re-sorts the list (and the welcome page's Recent list) after projects were opened.
function Update-RecentOrder {
    if (-not $script:RecentDirty) { return }
    $script:RecentDirty = $false
    $script:AllProjects = @(Sort-Projects $script:AllProjects)
    Refresh-List
    Update-Welcome
}

function Reload-Projects {
    $script:AllProjects = @(Get-Projects)
    Refresh-List
    Update-Welcome
}

function Test-ProjectMatch($p, $q) {
    return (-not $q) -or
        $p.Name.IndexOf($q, [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
        $p.Path.IndexOf($q, [StringComparison]::OrdinalIgnoreCase) -ge 0
}

function Refresh-List {
    $q = $txtSearch.Text.Trim()
    $lv.BeginUpdate()
    $lv.Items.Clear()
    $script:RecentEnd = -1   # index of the last recent row; a divider is drawn under it
    foreach ($p in $script:AllProjects) {
        if (-not (Test-ProjectMatch $p $q)) { continue }
        $item = New-Object System.Windows.Forms.ListViewItem($p.Name)
        [void]$item.SubItems.Add($p.Path)
        [void]$item.SubItems.Add($p.Source)
        $item.Tag = $p
        $item.ToolTipText = $p.Path
        [void]$lv.Items.Add($item)
        if ($script:RecentRank -and $script:RecentRank.ContainsKey($p.Path)) { $script:RecentEnd = $item.Index }
    }
    if ($script:RecentEnd -ge $lv.Items.Count - 1) { $script:RecentEnd = -1 }   # nothing below to divide from
    $lv.EndUpdate()
    if ($lv.Items.Count -gt 0 -and $lv.SelectedItems.Count -eq 0) { $lv.Items[0].Selected = $true }

    if ($script:AllProjects.Count -eq 0) {
        $lblStatus.Text = 'No projects yet - add a project folder or a root folder to get started.'
    } else {
        $lblStatus.Text = "$($lv.Items.Count) of $($script:AllProjects.Count) projects   $Mid   Enter to open   $Mid   Ctrl+Enter side by side   $Mid   Ctrl+B toggles the side bar"
    }
}

# ---------------------------------------------------------------- theme helpers
# The script stays ASCII so Windows PowerShell 5.1 reads it correctly; typographic characters come from code points.
$Ell = [string][char]0x2026
$Mid = [string][char]0x00B7

$script:UiFont    = New-Object System.Drawing.Font('Segoe UI', 9.5)
$script:BoldFont  = New-Object System.Drawing.Font('Segoe UI Semibold', 9.5)
$script:SmallFont = New-Object System.Drawing.Font('Segoe UI', 8.5)
$script:CapsFont  = New-Object System.Drawing.Font('Segoe UI Semibold', 8)
$script:TitleFont = New-Object System.Drawing.Font('Segoe UI Light', 24)
$script:H2Font    = New-Object System.Drawing.Font('Segoe UI', 12)
$script:Brush = @{}
foreach ($k in 'Bg', 'Surface', 'Raised', 'Hover', 'Selection', 'SelectionDim', 'Accent', 'Running') { $script:Brush[$k] = New-Object System.Drawing.SolidBrush([Palette]::$k) }
$script:BorderPen  = New-Object System.Drawing.Pen([Palette]::Border)
$script:FocusPen   = New-Object System.Drawing.Pen([Palette]::Accent)
$script:CellFormat = [System.Windows.Forms.TextFormatFlags]'Left, VerticalCenter, EndEllipsis, SingleLine, NoPrefix'
$script:Tip = New-Object System.Windows.Forms.ToolTip
[System.Windows.Forms.ToolStripManager]::Renderer = [DarkMenuColors]::CreateRenderer()   # also covers submenus

function New-Btn($text, [switch]$Primary) {
    $b = New-Object UiButton
    $b.Font = $script:UiFont
    $b.Text = $text
    $b.Primary = [bool]$Primary
    $b.Width = [System.Windows.Forms.TextRenderer]::MeasureText($text, $script:UiFont).Width + 36
    $b.Margin = '0,0,8,0'
    return $b
}

function New-Check($text, $checked) {
    $c = New-Object ToggleSwitch
    $c.Font = $script:UiFont
    $c.Text = $text
    $c.Checked = $checked
    $c.Margin = '22,0,0,0'
    return $c
}

# Borderless text box inside a panel that draws the frame (accent while focused). The panel's Tag is the text box.
function New-SearchBox($cue, $width) {
    $wrap = New-Object System.Windows.Forms.Panel
    $wrap.Size = New-Object System.Drawing.Size($width, 32)
    $wrap.BackColor = [Palette]::Raised
    $wrap.Padding = '32,8,10,4'
    $box = New-Object System.Windows.Forms.TextBox
    $box.Dock = 'Fill'; $box.BorderStyle = 'None'
    $box.BackColor = [Palette]::Raised; $box.ForeColor = [Palette]::Text
    $box.AccessibleDescription = $cue
    $wrap.Controls.Add($box)
    $wrap.Tag = $box; $box.Tag = $wrap
    $wrap.Add_Paint({
        param($s, $e)
        $pen = New-Object System.Drawing.Pen($(if ($this.Tag.Focused) { [Palette]::Accent } else { [Palette]::InputBorder }))
        $e.Graphics.DrawRectangle($pen, 0, 0, $this.Width - 1, $this.Height - 1)
        $pen.Dispose()
        [Glyphs]::Draw($e.Graphics, 'Search', (New-Object System.Drawing.Rectangle(6, 0, 22, $this.Height)), [Palette]::Muted)
    })
    $wrap.Add_Click({ [void]$this.Tag.Focus() })
    $box.Add_GotFocus({ $this.Tag.Invalidate() })
    $box.Add_LostFocus({ $this.Tag.Invalidate() })
    $box.Add_HandleCreated({ [UiNative]::SetCueBanner($this.Handle, $this.AccessibleDescription) })
    return $wrap
}

function New-Dialog($title, $w, $h) {
    $d = New-Object System.Windows.Forms.Form
    $d.Text = $title
    $d.Size = New-Object System.Drawing.Size($w, $h)
    $d.StartPosition = 'CenterParent'
    $d.MinimizeBox = $false; $d.MaximizeBox = $false; $d.ShowInTaskbar = $false; $d.ShowIcon = $false
    $d.SizeGripStyle = 'Hide'
    $d.BackColor = [Palette]::Bg; $d.ForeColor = [Palette]::Text
    $d.Font = $script:UiFont
    $d.Padding = '14,14,14,10'
    $d.Add_HandleCreated({ [UiNative]::DarkTitleBar($this.Handle, [Palette]::Bg) })
    return $d
}

function New-DialogBar {
    $bar = New-Object System.Windows.Forms.FlowLayoutPanel
    $bar.Dock = 'Bottom'; $bar.Height = 50; $bar.Padding = '0,14,0,0'
    $bar.FlowDirection = 'RightToLeft'; $bar.WrapContents = $false
    return $bar
}

function New-BorderFrame($inner) {
    $f = New-Object System.Windows.Forms.Panel
    $f.Dock = 'Fill'; $f.Padding = '1,1,1,1'; $f.BackColor = [Palette]::Border
    $f.Controls.Add($inner)
    return $f
}

function New-Menu {
    $m = New-Object System.Windows.Forms.ContextMenuStrip
    $m.Renderer = [DarkMenuColors]::CreateRenderer()
    $m.ShowImageMargin = $false
    $m.BackColor = [Palette]::Bg; $m.ForeColor = [Palette]::Text
    $m.Font = $script:UiFont
    return $m
}

# Menu item that can hold a dark submenu.
function New-MenuItem($text, $tag) {
    $mi = New-Object System.Windows.Forms.ToolStripMenuItem($text)
    $mi.ForeColor = [Palette]::Text
    $mi.Tag = $tag
    $mi.DropDown.BackColor = [Palette]::Bg
    $mi.DropDown.ShowImageMargin = $false
    return $mi
}

# Fills $parent's submenu with the other session tabs, each offering "Side by side" / "Stacked".
# $kind 'pane' moves the pane $source; 'tab' moves every pane of the tab $source.
function Fill-MoveTargets($parent, $kind, $source, $sourceTab) {
    while ($parent.DropDownItems.Count -gt 0) { $parent.DropDownItems[0].Dispose() }
    $targets = @(Get-SessionTabs | Where-Object { $_ -ne $sourceTab })
    foreach ($t in $targets) {
        $mi = New-MenuItem $t.Strip.Text $null
        foreach ($d in @(@('Side by side', 'Vertical'), @('Stacked', 'Horizontal'))) {
            $sub = New-MenuItem $d[0] @{ Kind = $kind; Source = $source; Dest = $t; Dir = $d[1] }
            $sub.Add_Click({
                $x = $this.Tag
                if ($x.Kind -eq 'pane') { Move-PaneInto $x.Source $x.Dest $x.Dir $null } else { Merge-Tab $x.Source $x.Dest $x.Dir }
            })
            [void]$mi.DropDownItems.Add($sub)
        }
        [void]$parent.DropDownItems.Add($mi)
    }
    $parent.Enabled = $targets.Count -gt 0
}

# Two-line list entry: project name over its path.
function Draw-ProjectItem($e, $items) {
    if ($e.Index -lt 0) { return }
    $p = $items[$e.Index]
    $b = $e.Bounds
    $sel = ($e.State -band [System.Windows.Forms.DrawItemState]::Selected) -ne 0
    $e.Graphics.FillRectangle($(if ($sel) { $script:Brush.Selection } else { $script:Brush.Bg }), $b)
    if ($sel) { $e.Graphics.FillRectangle($script:Brush.Accent, $b.X, $b.Y, 3, $b.Height) }
    $r1 = New-Object System.Drawing.Rectangle(($b.X + 14), ($b.Y + 5), ($b.Width - 20), 20)
    $r2 = New-Object System.Drawing.Rectangle(($b.X + 14), ($b.Y + 23), ($b.Width - 20), 17)
    [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, $p.Name, $script:BoldFont, $r1, [Palette]::Text, $script:CellFormat)
    [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, $p.Path, $script:SmallFont, $r2, [Palette]::Muted, $script:CellFormat)
}

# ---------------------------------------------------------------- launching
$script:HasWT = [bool](Get-Command wt.exe -ErrorAction SilentlyContinue)

# $resumeId continues that conversation (a pane switched over from the chat view, or reopened); $newId starts a new
# one under that id, so the pane knows which transcript is its own; -NoRun leaves out /run; $model (picked in the
# chat view) carries over when a pane switches to the terminal.
function Get-ClaudeCmd($proj, $resumeId, [switch]$NoRun, $newId, $model) {
    $cmd = 'claude'
    if ($model -and $model -ne 'default' -and $model -match '^[A-Za-z0-9._\[\]-]+$') { $cmd += " --model $model" }
    if ($resumeId) { $cmd += " --resume $resumeId" }
    elseif ($newId) { $cmd += " --session-id $newId" }
    elseif ($chkContinue.Checked) { $cmd += ' --continue' }
    if ($chkRemote.Checked) { $cmd += " --remote-control $(Get-RemoteName $proj)" }
    if ($chkRun.Checked -and -not $NoRun) { $cmd += ' /run' }   # first prompt: Claude's /run skill starts the project's app
    return $cmd
}

# The Remote Control session's name: the project's, in plain characters only, so no quoting is needed.
function Get-RemoteName($proj) { return ($proj.Name -replace '[^A-Za-z0-9._-]+', '-').Trim('-') }

# Avoid a trailing backslash escaping the closing quote (e.g. "C:\")
function Get-QuotableDir($path) {
    $dir = $path.TrimEnd('\')
    if ($dir -match ':$') { $dir += '\.' }
    return $dir
}

# Opens the projects in one Windows Terminal tab (split side by side when there are several),
# or with -Tabs, each in its own tab. One wt.exe call either way, so the tabs land in the same window.
function Open-External($projs, [switch]$Tabs) {
    if ($script:HasWT) {
        $parts = for ($i = 0; $i -lt $projs.Count; $i++) {
            $p = $projs[$i]
            $cmd   = Get-ClaudeCmd $p
            $verb  = if ($i -eq 0 -or $Tabs) { 'new-tab' } else { 'split-pane -V' }
            $title = ($p.Name -replace '[;"]', '')
            $dir   = (Get-QuotableDir $p.Path) -replace ';', '\;'   # wt splits commands on any unescaped ';', even inside quotes
            "$verb --title `"$title`" --suppressApplicationTitle -d `"$dir`" cmd /k $cmd"
        }
        Start-Process -FilePath 'wt.exe' -ArgumentList ("-w $WindowName " + ($parts -join ' ; '))
    } else {
        foreach ($p in $projs) {
            $title = $p.Name -replace '([&|<>^()])', '^$1'   # cmd metacharacters in a folder name would end the title command
            Start-Process -FilePath 'cmd.exe' -ArgumentList "/k title $title & $(Get-ClaudeCmd $p)" -WorkingDirectory $p.Path
        }
    }
    foreach ($p in $projs) { Note-Recent $p }
}

function Get-SelectedProjects {
    $sel = @($lv.SelectedItems)
    if ($sel.Count -eq 0 -and $lv.Items.Count -gt 0) { $sel = @($lv.Items[0]) }
    return @($sel | ForEach-Object { $_.Tag })
}

function Open-Selected {
    $projs = @(Get-SelectedProjects)
    if ($chkExternal.Checked) {
        if ($projs.Count -gt 0) { Open-External $projs -Tabs }
    } else {
        foreach ($p in $projs) { [void](Open-InNewTab $p) }
    }
    Update-RecentOrder
}

function Open-SideBySide {
    $projs = @(Get-SelectedProjects)
    if ($projs.Count -eq 0) { return }
    if ($projs.Count -gt $MaxPanes) {
        [System.Windows.Forms.MessageBox]::Show("Only the first $MaxPanes projects will be opened side by side.",
            'Agent Tabs', 'OK', 'Information') | Out-Null
        $projs = $projs[0..($MaxPanes - 1)]
    }
    if ($chkExternal.Checked) { Open-External $projs } else { Open-Grid $projs }
    Update-RecentOrder
}

# ---------------------------------------------------------------- embedded sessions
# Each session is a conhost.exe window (running cmd /k claude) docked into a pane.
# conhost.exe is started explicitly so Windows 11 doesn't hand the console off to Windows Terminal.
# A tab's body holds either one pane or a tree of SplitContainers with a pane at every leaf.

# Starts the console without waiting for its window: the pane shows "Starting..." and $dockTimer docks
# the window once it appears, so opening several panes doesn't stall the launcher.
$ConsoleTimeout = 10   # seconds for the console window to appear

# The docked consoles' look, kept in HKCU\Console\<ConsoleTitle> (only consoles started with that title use it):
# the IDE's terminal colours on the editor background, a modern monospace font, a bar cursor. Written at every
# start, so it follows the launcher; a change made in a console's Properties dialog lasts until then.
$ConsoleTitle = 'AgentTabs.Console'
$ConsolePad   = @{ Left = 10; Top = 6; Right = 4; Bottom = 2 }   # breathing room inside each pane
$ConsoleBg    = [Palette]::Bg
function Set-ConsoleTheme {
    # Windows console order: black, blue, green, cyan, red, magenta, yellow, white, then the bright ones
    $colors = @('1F1F1F', '2472C8', '0DBC79', '11A8CD', 'CD3131', 'BC3FBC', 'E5E510', 'CCCCCC',
                '666666', '3B8EEA', '23D18B', '29B8DB', 'F14C4C', 'D670D6', 'F5F543', 'F2F2F2')
    $face = 'Consolas'
    try {
        $fonts = (New-Object System.Drawing.Text.InstalledFontCollection).Families | ForEach-Object Name
        foreach ($f in @('Cascadia Mono', 'Consolas')) { if ($fonts -contains $f) { $face = $f; break } }
    } catch { }
    try {
        $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey("Console\$ConsoleTitle")
        for ($i = 0; $i -lt 16; $i++) {
            $rgb = [Convert]::ToInt32($colors[$i], 16)
            $bgr = (($rgb -band 0xFF) -shl 16) -bor ($rgb -band 0xFF00) -bor (($rgb -shr 16) -band 0xFF)   # COLORREF is 0x00BBGGRR
            $key.SetValue(('ColorTable{0:D2}' -f $i), $bgr, 'DWord')
        }
        $values = [ordered]@{
            ScreenColors = 0x07; PopupColors = 0x8F           # light grey on the background; popups bright on grey
            FaceName = $face; FontFamily = 0x36; FontWeight = 400
            FontSize = 0x00100000                             # 16 px cell height (Ctrl+mouse wheel zooms)
            CursorType = 1; CursorSize = 25                   # vertical bar
            QuickEdit = 1; InsertMode = 1
            TerminalScrolling = 1                             # no scrolling past the last line written
        }
        foreach ($n in $values.Keys) {
            $v = $values[$n]
            if ($v -is [string]) { $key.SetValue($n, $v, 'String') } else { $key.SetValue($n, [int]$v, 'DWord') }
        }
        $key.Close()
    } catch { }   # the consoles then just look like ordinary ones
}
Set-ConsoleTheme

function Start-Console($proj, $resumeId, [switch]$NoRun, $model) {
    $newId = $null
    if (-not $resumeId -and $chkContinue.Checked) { $s = Find-LatestSession $proj.Path; if ($s) { $resumeId = $s.Id } }
    if (-not $resumeId) { $newId = [guid]::NewGuid().ToString() }
    try {
        $p = [ConsoleDock]::StartConsole("cmd.exe /k $(Get-ClaudeCmd $proj $resumeId -NoRun:$NoRun -newId $newId -model $model)", $proj.Path, $ConsoleTitle)
    } catch {
        [System.Windows.Forms.MessageBox]::Show("Could not start a console for $($proj.Name).`n`n$_", 'Agent Tabs', 'OK', 'Error') | Out-Null
        return $null
    }
    Note-Recent $proj
    $dockTimer.Start()
    return [pscustomobject]@{ Mode = 'console'; Proc = $p; Hwnd = [IntPtr]::Zero; ResumeId = $(if ($resumeId) { $resumeId } else { $newId }) }
}

# ---- chat sessions
# A chat pane runs "claude -p" in stream-json mode inside a ChatView instead of docking a console. Both kinds keep
# their conversations in the same transcripts, so switching a pane between them carries the conversation over.

# Claude Code's transcripts for a folder: ~/.claude/projects/<the path with every other character as '-'>
function Get-TranscriptDir($path) {
    $home_ = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $env:USERPROFILE '.claude' }
    $dir = Join-Path (Join-Path $home_ 'projects') ($path -replace '[^A-Za-z0-9]', '-')
    if (Test-Path -LiteralPath $dir -PathType Container) { return $dir }
    return $null
}

# The newest conversation in a project (optionally only one written to since $since): its id and transcript.
function Find-LatestSession($path, $since) {
    $dir = Get-TranscriptDir $path
    if (-not $dir) { return $null }
    $f = Get-ChildItem -LiteralPath $dir -Filter '*.jsonl' -File -ErrorAction SilentlyContinue |
         Where-Object { $_.BaseName -match '^[0-9a-f]{8}-[0-9a-f-]{27}$' -and (-not $since -or $_.LastWriteTime -ge $since) } |
         Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($f) { return [pscustomobject]@{ Id = $f.BaseName; File = $f.FullName } }
    return $null
}

# The conversation a running console is on, from Claude Code's record of its process
# (~/.claude/sessions/<pid>.json, which follows /clear and /resume). The console is conhost -> cmd -> claude.
function Get-ConsoleLiveSession($pane) {
    if (-not $pane.Proc -or $pane.Proc.HasExited) { return $null }
    $home_ = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $env:USERPROFILE '.claude' }
    $dir = Join-Path $home_ 'sessions'
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { return $null }
    try { $procs = @(Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId -ErrorAction Stop) } catch { return $null }
    $kids = @{}
    foreach ($p in $procs) { $kids[[int]$p.ParentProcessId] += @([int]$p.ProcessId) }
    $queue = New-Object System.Collections.Generic.Queue[int]
    foreach ($k in @($kids[[int]$pane.Proc.Id])) { if ($k) { $queue.Enqueue($k) } }
    $seen = 0
    while ($queue.Count -gt 0 -and $seen -lt 50) {
        $id = $queue.Dequeue(); $seen++
        $f = Join-Path $dir "$id.json"
        if (Test-Path -LiteralPath $f) {
            try { $j = Get-Content -LiteralPath $f -Raw | ConvertFrom-Json; if ($j.sessionId) { return [string]$j.sessionId } } catch { }
        }
        foreach ($k in @($kids[$id])) { if ($k) { $queue.Enqueue($k) } }
    }
    return $null
}

# The conversation a pane is showing: a chat pane knows it; a console pane was started with a known id, and its
# claude process's record says where it moved since (e.g. after /clear).
function Get-PaneSessionId($pane) {
    if ($pane.Mode -eq 'chat') {
        if ($pane.Chat -and $pane.Chat.SessionId) { return $pane.Chat.SessionId }
        return $pane.ResumeId
    }
    $live = Get-ConsoleLiveSession $pane
    if ($live) { return $live }
    return $pane.ResumeId
}

function Find-SessionFile($path, $id) {
    $dir = Get-TranscriptDir $path
    if (-not $dir -or -not $id) { return $null }
    $f = Join-Path $dir "$id.jsonl"
    if (Test-Path -LiteralPath $f) { return $f }
    return $null
}

# Starts a session for a new pane: a chat or a console, as $mode says. By default it's a chat when Chat view is on.
# Either kind gets Remote Control when that setting is on.
# $session (a pane reopened from last time) continues that conversation, if its transcript is still there.
function Start-Session($proj, $mode, $session) {
    if ($session -and -not (Find-SessionFile $proj.Path $session)) { $session = $null }
    if (-not $mode) { $mode = if ($chkChat.Checked) { 'chat' } else { 'console' } }
    if ($mode -ne 'chat') { return (Start-Console $proj $session) }
    Note-Recent $proj
    $resume = $session
    if (-not $resume -and $chkContinue.Checked) { $s = Find-LatestSession $proj.Path; if ($s) { $resume = $s.Id } }
    return [pscustomobject]@{ Mode = 'chat'; Proc = $null; Hwnd = [IntPtr]::Zero; ResumeId = $resume }
}

# Puts a ChatView into the pane, shows the conversation so far when resuming one, and starts claude.
function Start-PaneChat($pane, $resumeId, [switch]$FirstStart) {
    $chat = New-Object ChatView
    $chat.Dock = 'Fill'
    $chat.Tag = $pane
    $chat.add_BusyChanged({ $sessList.Invalidate() })
    $pane.View.Controls.Add($chat)
    $pane.Chat = $chat
    $pane.ResumeId = $resumeId
    if ($chkRemote.Checked) { $chat.RemoteName = Get-RemoteName $pane.Project }   # turned on once claude starts
    if ($resumeId) {
        $file = Find-SessionFile $pane.Project.Path $resumeId
        if ($file) { $chat.LoadHistory($file) }
    }
    $chat.Start($pane.Project.Path, $(if ($resumeId) { "--resume $resumeId" } else { '' }))
    if ($FirstStart -and $chkRun.Checked) { $chat.SendText('/run') }
}

# Closes a docked console and waits (up to 3 s) for claude to exit, so its transcript is complete.
function Stop-PaneConsole($pane) {
    if (-not $pane.Proc -or $pane.Proc.HasExited) { return }
    if ($pane.Hwnd -ne [IntPtr]::Zero) { [void][ConsoleDock]::PostMessage($pane.Hwnd, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) }   # WM_CLOSE
    if (-not $pane.Proc.WaitForExit(3000)) { & taskkill.exe /T /F /PID $pane.Proc.Id 2>&1 | Out-Null }
}

# Switches a pane between the chat view and the console, continuing the same conversation.
function Switch-PaneMode($pane) {
    if (-not $pane -or $pane.Closing) { return }
    if ($pane.Mode -eq 'chat') {
        $id = if ($pane.Chat.SessionId) { $pane.Chat.SessionId } else { $pane.ResumeId }
        $model = $pane.Chat.ModelChoice
        $pane.Chat.StopAndWait(3000)
        $c = Start-Console $pane.Project $id -NoRun -model $model
        if (-not $c) { return }   # the chat stays, stopped; sending a message starts it again
        $pane.View.Controls.Remove($pane.Chat)
        $pane.Chat.Dispose()
        $pane.Chat = $null
        $pane.Mode = 'console'; $pane.Proc = $c.Proc; $pane.Hwnd = [IntPtr]::Zero; $pane.ResumeId = $c.ResumeId
        $pane.Started = Get-Date; $pane.Failed = $false; $pane.Fresh = $true
        $pane.View.Controls.Add((New-StartingLabel))
    } else {
        if ($pane.Hwnd -eq [IntPtr]::Zero) { return }   # still starting
        $id = Get-PaneSessionId $pane
        Stop-PaneConsole $pane
        foreach ($c in @($pane.View.Controls)) { $c.Dispose() }
        $pane.Mode = 'chat'; $pane.Proc = $null; $pane.Hwnd = [IntPtr]::Zero
        Start-PaneChat $pane $id
    }
    Update-ModeButton $pane
    Set-ActivePane $pane $true
    $sessList.Invalidate()
    $script:SavePending = $true
}

function Update-ModeButton($pane) {
    $chat = ($pane.Mode -eq 'chat')
    $pane.ModeButton.Glyph = if ($chat) { 'Terminal' } else { 'Chat' }
    $script:Tip.SetToolTip($pane.ModeButton, $(if ($chat) { 'Switch to the terminal (same conversation)' } else { 'Switch to the chat view (same conversation)' }))
}

# A pane has finished when its console or claude process has exited.
function Test-PaneExited($pane) {
    if ($pane.Mode -eq 'chat') { return -not $pane.Chat.Running }
    return $pane.Proc.HasExited
}

function New-StartingLabel {
    $l = New-Object System.Windows.Forms.Label   # until the console window is docked
    $l.Dock = 'Fill'; $l.TextAlign = 'MiddleCenter'
    $l.ForeColor = [Palette]::Muted; $l.Text = "Starting$Ell"
    return $l
}

# Docks a started console into its pane once its window exists.
function Dock-Console($pane) {
    [ConsoleDock]::Embed($pane.Hwnd, $pane.View.Handle)
    foreach ($c in @($pane.View.Controls)) { $c.Dispose() }   # the "Starting..." note
    $pane.Fresh = $true   # conhost only paints after a later re-fit
    Fit-Pane $pane
    $sessList.Invalidate()   # no longer "starting"
    if ($pane.Tab -eq (Get-SelectedTab) -and (Get-ActivePane $pane.Tab) -eq $pane -and $form.ContainsFocus) { Focus-Pane $pane }
}

function Update-PendingConsoles {
    $waiting = 0
    foreach ($pane in (Get-AllPanes)) {
        if ($pane.Mode -eq 'chat' -or $pane.Hwnd -ne [IntPtr]::Zero -or $pane.Failed -or $pane.Closing) { continue }   # closed while starting: not a failure
        $h = if ($pane.Proc.HasExited) { [IntPtr]::Zero } else { [ConsoleDock]::FindConsoleWindow($pane.Proc.Id) }
        if ($h -ne [IntPtr]::Zero) { $pane.Hwnd = $h; Dock-Console $pane; continue }
        if ($pane.Proc.HasExited -or ((Get-Date) - $pane.Started).TotalSeconds -gt $ConsoleTimeout) {
            $pane.Failed = $true   # Update-Sessions removes it
            if (-not $pane.Proc.HasExited) { & taskkill.exe /T /F /PID $pane.Proc.Id 2>&1 | Out-Null }
            $script:FailedStarts += @($pane.Project.Name)
            continue
        }
        $waiting++
    }
    if ($waiting -eq 0) { $dockTimer.Stop() }
}

function New-Tab {
    $body = New-Object System.Windows.Forms.Panel
    $body.Dock = 'Fill'; $body.BackColor = [Palette]::Bg; $body.Visible = $false
    $content.Controls.Add($body)
    $tab = [pscustomobject]@{
        IsHome = $false; Body = $body; Active = $null
        Panes  = (New-Object System.Collections.Generic.List[object])
        Strip  = (New-Object StripTab)
    }
    $tab.Strip.Tag = $tab
    $strip.Tabs.Add($tab.Strip)
    $strip.Invalidate()
    return $tab
}

# A pane: header (name, path, split/close buttons) above the panel the console is docked into.
function New-Pane($tab, $proj, $console) {
    # an editor group: 1px outline (the frame's own colour showing through its padding; accent when active)
    $frame = New-Object System.Windows.Forms.Panel
    $frame.Dock = 'Fill'; $frame.BackColor = [Palette]::Border; $frame.Padding = '1,1,1,1'

    $header = New-Object System.Windows.Forms.Panel
    $header.Dock = 'Top'; $header.Height = 30; $header.BackColor = [Palette]::Surface

    $badge = New-Object System.Windows.Forms.PictureBox
    $badge.Dock = 'Left'; $badge.Width = 32; $badge.SizeMode = 'CenterImage'
    $badge.BackColor = [System.Drawing.Color]::Transparent
    $badge.Image = [Glyphs]::Avatar($proj.Name, 16)

    $title = New-Object PaneTitle   # project name and folder on one baseline
    $title.Dock = 'Fill'
    $title.Font = $script:BoldFont; $title.SubFont = $script:SmallFont
    $title.ForeColor = [Palette]::Text
    $title.Text = $proj.Name; $title.Subtitle = $proj.Path

    $btns = New-Object System.Windows.Forms.FlowLayoutPanel
    $btns.Dock = 'Right'; $btns.AutoSize = $true; $btns.WrapContents = $false
    $btns.Padding = '0,3,4,0'; $btns.BackColor = [System.Drawing.Color]::Transparent

    $view = New-Object System.Windows.Forms.Panel
    $view.Dock = 'Fill'; $view.BackColor = $ConsoleBg   # the console's own background, so the padding blends in
    if ($console.Mode -ne 'chat') { $view.Controls.Add((New-StartingLabel)) }

    $pane = [pscustomobject]@{
        Mode = $console.Mode; Proc = $console.Proc; Hwnd = $console.Hwnd; Chat = $null; ResumeId = $console.ResumeId
        Project = $proj; Closing = $null; Fresh = $true; Started = (Get-Date); Failed = $false
        Tab = $tab; Frame = $frame; View = $view; Header = $header; NameLabel = $title; ModeButton = $null
    }

    foreach ($spec in @(@('Chat', ''), @('SplitRight', 'Split right (side by side)'), @('SplitDown', 'Split down (stacked)'),
                        @('More', 'More: pop out to a new tab, move into another tab'), @('Close', 'Close pane'))) {
        $b = New-Object GlyphButton
        $b.Glyph = $spec[0]; $b.Danger = ($spec[0] -eq 'Close'); $b.Margin = '1,0,1,0'; $b.Tag = $pane
        $script:Tip.SetToolTip($b, $spec[1])
        if ($spec[0] -eq 'Chat') { $pane.ModeButton = $b }
        $b.Add_Click({
            switch ("$($this.Glyph)") {
                'Chat'       { Switch-PaneMode $this.Tag }
                'Terminal'   { Switch-PaneMode $this.Tag }
                'SplitRight' { Split-Interactive $this.Tag 'Vertical' }
                'SplitDown'  { Split-Interactive $this.Tag 'Horizontal' }
                'More'       { $paneMenu.Show($this, (New-Object System.Drawing.Point(0, $this.Height))) }
                'Close'      { Close-Pane $this.Tag }
            }
        })
        $btns.Controls.Add($b)
    }

    foreach ($c in @($header, $badge, $title)) {
        $c.Tag = $pane
        $script:Tip.SetToolTip($c, 'Click a pane or press Ctrl+Arrow keys to move between panes. Right-click for more.')
        $c.ContextMenuStrip = $paneMenu
        $c.Add_MouseDown({ Set-ActivePane $this.Tag $true })
    }
    $header.Controls.AddRange(@($title, $btns, $badge))
    $view.Tag = $pane
    $view.Add_Resize({ Fit-Pane $this.Tag })
    $view.Add_MouseDown({ Set-ActivePane $this.Tag $true })   # a click in the padding around the console

    $frame.Controls.AddRange(@($view, $header))
    $tab.Panes.Add($pane)
    Update-ModeButton $pane
    if ($pane.Mode -eq 'chat') { Start-PaneChat $pane $console.ResumeId -FirstStart }
    return $pane
}

function Attach-Pane($pane) {
    if ($pane.Hwnd -ne [IntPtr]::Zero) { Dock-Console $pane }
    Set-ActivePane $pane $true
    Update-TabTitle $pane.Tab
}

function Open-InNewTab($proj, $mode, $session) {
    $c = Start-Session $proj $mode $session
    if (-not $c) { return $null }
    $tab = New-Tab
    $pane = New-Pane $tab $proj $c
    $tab.Body.Controls.Add($pane.Frame)
    Select-Tab $tab
    Attach-Pane $pane
    return $pane
}

# Orientation 'Vertical' = side by side, 'Horizontal' = stacked.
function New-Split($orientation) {
    $sc = New-Object System.Windows.Forms.SplitContainer
    $sc.Size = New-Object System.Drawing.Size(4000, 4000)   # room for the min sizes until it's docked
    $sc.Orientation = $orientation
    $sc.SplitterWidth = 4; $sc.TabStop = $false
    $sc.BackColor = [Palette]::Bg   # the splitter is a thin gap between panes that lights up on hover
    $sc.Add_Paint({
        param($s, $e)
        if ($s.Tag) { $e.Graphics.FillRectangle($script:Brush.Accent, $s.SplitterRectangle) }
    })
    $sc.Add_MouseMove({
        param($s, $e)
        $hot = $s.SplitterRectangle.Contains($e.Location)
        if ($hot -ne [bool]$s.Tag) { $s.Tag = $hot; $s.Invalidate() }
    })
    $sc.Add_MouseLeave({ $this.Tag = $false; $this.Invalidate() })
    $sc.Panel1.BackColor = [Palette]::Bg; $sc.Panel2.BackColor = [Palette]::Bg
    $sc.Panel1MinSize = 60; $sc.Panel2MinSize = 60
    $sc.Dock = 'Fill'
    $sc.Add_SplitterMoved({ Focus-Pane (Get-ActivePane (Get-SelectedTab)) })
    return $sc
}

# Replaces $target's frame with a split holding it and $pane's frame (the frames keep their consoles).
function Insert-Beside($target, $pane, $orientation) {
    $sc = New-Split $orientation
    $parent = $target.Frame.Parent
    $parent.Controls.Remove($target.Frame)
    $parent.Controls.Add($sc)
    $sc.Panel1.Controls.Add($target.Frame)
    $sc.Panel2.Controls.Add($pane.Frame)
}

# Splits $pane with a new session for $proj.
function Split-Pane($pane, $orientation, $proj, $mode, $session) {
    $c = Start-Session $proj $mode $session
    if (-not $c) { return $null }
    $tab = $pane.Tab
    $new = New-Pane $tab $proj $c
    Insert-Beside $pane $new $orientation

    Select-Tab $tab
    Even-Panes $tab
    Attach-Pane $new
    foreach ($p in $tab.Panes) { Fit-Pane $p }
    return $new
}

function Split-Interactive($pane, $orientation) {
    if (-not $pane) { return }
    if ($pane.Tab.Panes.Count -ge $MaxPanes) {
        [System.Windows.Forms.MessageBox]::Show("A tab can hold up to $MaxPanes panes.", 'Agent Tabs', 'OK', 'Information') | Out-Null
        return
    }
    $proj = Pick-Project $(if ($orientation -eq 'Vertical') { 'Split right' } else { 'Split down' }) $pane.Project
    if ($proj) { [void](Split-Pane $pane $orientation $proj) }
}

# Splits the selected projects from the list into the most recently used session tab.
function Split-FromList($orientation) {
    $tab = $script:LastTab
    if (-not $tab -or -not $strip.Tabs.Contains($tab.Strip)) { return }
    $target = Get-ActivePane $tab
    foreach ($p in @(Get-SelectedProjects)) {
        if ($tab.Panes.Count -ge $MaxPanes) { break }
        $new = Split-Pane $target $orientation $p
        if ($new) { $target = $new }
    }
}

# New tab with the projects in a grid: up to 3 side by side, otherwise two rows.
function Open-Grid($projs) {
    $n = $projs.Count
    $first = Open-InNewTab $projs[0]
    if (-not $first) { return }
    $cols = if ($n -le 3) { $n } else { [int][Math]::Ceiling($n / 2) }
    $row = New-Object System.Collections.Generic.List[object]
    $row.Add($first)
    for ($i = 1; $i -lt $cols; $i++) {
        $p = Split-Pane $row[$row.Count - 1] 'Vertical' $projs[$i]
        if ($p) { $row.Add($p) }
    }
    for ($i = $cols; $i -lt $n; $i++) {
        [void](Split-Pane $row[($i - $cols) % $row.Count] 'Horizontal' $projs[$i])
    }
    Even-Panes $first.Tab
    Set-ActivePane $first $true
}

# Number of panes laid out along $orientation inside $ctl (nested splits of the other direction count as one).
function Get-Span($ctl, $orientation) {
    if ($ctl -is [System.Windows.Forms.SplitContainer] -and $ctl.Orientation -eq $orientation) {
        return (Get-Span $ctl.Panel1.Controls[0] $orientation) + (Get-Span $ctl.Panel2.Controls[0] $orientation)
    }
    return 1
}

function Even-Split($ctl) {
    if (-not ($ctl -is [System.Windows.Forms.SplitContainer])) { return }
    $a = Get-Span $ctl.Panel1.Controls[0] $ctl.Orientation
    $b = Get-Span $ctl.Panel2.Controls[0] $ctl.Orientation
    $len = if ($ctl.Orientation -eq 'Vertical') { $ctl.Width } else { $ctl.Height }
    try { $ctl.SplitterDistance = [int](($len - $ctl.SplitterWidth) * $a / ($a + $b)) } catch { }
    Even-Split $ctl.Panel1.Controls[0]
    Even-Split $ctl.Panel2.Controls[0]
}

function Even-Panes($tab) {
    if ($tab -and $tab.Body.Controls.Count -gt 0) { Even-Split $tab.Body.Controls[0] }
}

# Takes a pane out of its tab without touching its console; its sibling takes over the parent split's
# space, and a tab left empty is removed. The caller re-homes or disposes $pane.Frame.
function Detach-Pane($pane) {
    $tab = $pane.Tab
    [void]$tab.Panes.Remove($pane)
    $pane.Fresh = $true   # a re-parented console only repaints after a later re-fit
    foreach ($p in $tab.Panes) { $p.Fresh = $true }
    $parent = $pane.Frame.Parent
    $parent.Controls.Remove($pane.Frame)
    if ($parent -is [System.Windows.Forms.SplitterPanel]) {
        $sc = $parent.Parent
        $other = if ($sc.Panel1 -eq $parent) { $sc.Panel2 } else { $sc.Panel1 }
        $keep = $other.Controls[0]
        $outer = $sc.Parent
        $other.Controls.Remove($keep)
        $outer.Controls.Remove($sc)
        $outer.Controls.Add($keep)
        $sc.Dispose()
    }
    if ($tab.Panes.Count -eq 0) { Remove-Tab $tab; return }
    if ($tab.Active -eq $pane) { $tab.Active = $null }
    Set-ActivePane (Get-ActivePane $tab) $false
    Update-TabTitle $tab
    foreach ($p in $tab.Panes) { Fit-Pane $p }
}

# Drops a pane whose console has exited.
function Remove-Pane($pane) {
    $tab = $pane.Tab
    Detach-Pane $pane
    $pane.Frame.Dispose()
    if ($tab.Panes.Count -gt 0 -and $tab -eq (Get-SelectedTab)) { Focus-Pane (Get-ActivePane $tab) }
}

# Moves a pane of a split into a tab of its own.
function Pop-OutPane($pane) {
    if (-not $pane -or $pane.Tab.Panes.Count -lt 2) { return }
    Detach-Pane $pane
    $tab = New-Tab
    $pane.Tab = $tab
    $tab.Panes.Add($pane)
    $tab.Body.Controls.Add($pane.Frame)
    Select-Tab $tab
    Set-ActivePane $pane $true
    Update-TabTitle $tab
    Fit-Pane $pane
}

# Moves a pane into another tab, split beside $target (default: that tab's active pane).
function Move-PaneInto($pane, $dst, $orientation, $target) {
    if (-not $target) { $target = Get-ActivePane $dst }
    if (-not $target -or $pane.Tab -eq $dst) { return }
    if ($dst.Panes.Count -ge $MaxPanes) {
        [System.Windows.Forms.MessageBox]::Show("A tab can hold up to $MaxPanes panes.", 'Agent Tabs', 'OK', 'Information') | Out-Null
        return
    }
    Detach-Pane $pane
    $pane.Tab = $dst
    $dst.Panes.Add($pane)
    Insert-Beside $target $pane $orientation
    foreach ($p in $dst.Panes) { $p.Fresh = $true }
    Select-Tab $dst
    Even-Panes $dst
    Set-ActivePane $pane $true
    Update-TabTitle $dst
    foreach ($p in $dst.Panes) { Fit-Pane $p }
}

# Moves every pane of tab $src into tab $dst, one after another along $orientation.
function Merge-Tab($src, $dst, $orientation) {
    if ($src.Panes.Count + $dst.Panes.Count -gt $MaxPanes) {
        [System.Windows.Forms.MessageBox]::Show("A tab can hold up to $MaxPanes panes.", 'Agent Tabs', 'OK', 'Information') | Out-Null
        return
    }
    $target = Get-ActivePane $dst
    foreach ($p in $src.Panes.ToArray()) {
        Move-PaneInto $p $dst $orientation $target
        $target = $p
    }
}

function Remove-Tab($tab) {
    $idx = $strip.Tabs.IndexOf($tab.Strip)
    $wasSelected = ($strip.SelectedIndex -eq $idx)
    [void]$strip.Tabs.Remove($tab.Strip)
    $content.Controls.Remove($tab.Body)
    $tab.Body.Dispose()
    if ($script:LastTab -eq $tab) { $script:LastTab = @(Get-SessionTabs) | Select-Object -Last 1 }
    if ($wasSelected) { Select-Tab $strip.Tabs[[Math]::Max(0, $idx - 1)].Tag }
    elseif ($strip.SelectedIndex -gt $idx) { $strip.SelectedIndex = $strip.SelectedIndex - 1 }
    $strip.Invalidate()
    Update-OpenMarks
}

function Select-Tab($tab) {
    $strip.SelectedIndex = $strip.Tabs.IndexOf($tab.Strip)
    $tab.Body.Visible = $true
    $tab.Body.BringToFront()
    foreach ($t in $strip.Tabs) { if ($t.Tag -ne $tab) { $t.Tag.Body.Visible = $false } }
    Update-RecentOrder
    $sessList.Invalidate()
    if ($tab.IsHome) {
        if ($viewProjects.Visible -and $sideBar.Visible) { [void]$txtSearch.Focus() }
    } else {
        $script:LastTab = $tab
        foreach ($p in $tab.Panes) { Fit-Pane $p }
        Focus-Pane (Get-ActivePane $tab)
    }
}

# Moves to the nearest pane on the given side of the active one ('left', 'right', 'up', 'down').
function Move-PaneFocus($dir) {
    $tab = Get-SelectedTab
    $cur = Get-ActivePane $tab
    if (-not $cur -or $tab.Panes.Count -lt 2) { return }
    $a = $cur.Frame.RectangleToScreen($cur.Frame.ClientRectangle)
    $best = $null; $bestScore = [double]::MaxValue
    foreach ($p in $tab.Panes) {
        if ($p -eq $cur) { continue }
        $r = $p.Frame.RectangleToScreen($p.Frame.ClientRectangle)
        $gap = switch ($dir) {
            'left'  { $a.Left - $r.Right }
            'right' { $r.Left - $a.Right }
            'up'    { $a.Top - $r.Bottom }
            'down'  { $r.Top - $a.Bottom }
        }
        if ($gap -lt -8) { continue }   # not on that side
        # nearest side first, then the one best lined up with the active pane
        $off = if ($dir -in 'left', 'right') { [Math]::Abs(($r.Top + $r.Bottom) - ($a.Top + $a.Bottom)) }
               else { [Math]::Abs(($r.Left + $r.Right) - ($a.Left + $a.Right)) }
        $score = [Math]::Max(0, $gap) * 100000 + $off
        if ($score -lt $bestScore) { $best = $p; $bestScore = $score }
    }
    if ($best) { Set-ActivePane $best $true }
}

# Keyboard commands: "next" / "prev" wrap around; "tab:N" jumps to tab N (9 = last tab); "pane:<dir>" moves between splits.
function Invoke-TabCommand($name) {
    $n = $strip.Tabs.Count
    if ($name -match '^pane:(\w+)$') { Move-PaneFocus $Matches[1] }
    elseif ($name -eq 'next') { Select-Tab $strip.Tabs[($strip.SelectedIndex + 1) % $n].Tag }
    elseif ($name -eq 'prev') { Select-Tab $strip.Tabs[($strip.SelectedIndex - 1 + $n) % $n].Tag }
    elseif ($name -match '^tab:(\d)$') {
        $i = if ($Matches[1] -eq '9') { $n } else { [int]$Matches[1] }
        if ($i -le $n) { Select-Tab $strip.Tabs[$i - 1].Tag }
    }
}

function Get-SelectedTab {
    $i = $strip.SelectedIndex
    if ($i -ge 0 -and $i -lt $strip.Tabs.Count) { return $strip.Tabs[$i].Tag }
    return $homeTab
}

function Get-SessionTabs { @($strip.Tabs | Where-Object { -not $_.Tag.IsHome } | ForEach-Object { $_.Tag }) }

function Get-AllPanes { @(Get-SessionTabs | ForEach-Object { $_.Panes }) }

function Get-ActivePane($tab) {
    if (-not $tab -or $tab.Panes.Count -eq 0) { return $null }
    if ($tab.Active -and $tab.Panes.Contains($tab.Active)) { return $tab.Active }
    return $tab.Panes[0]
}

function Set-ActivePane($pane, $focus) {
    if (-not $pane) { return }
    $tab = $pane.Tab
    $tab.Active = $pane
    $multi = $tab.Panes.Count -gt 1
    foreach ($p in $tab.Panes) {
        $on = ($p -eq $pane)
        $p.Frame.BackColor  = if ($on -and $multi) { [Palette]::ActiveRim } else { [Palette]::Border }
        $p.Header.BackColor = if ($on -and $multi) { [Palette]::ActiveHeader } else { [Palette]::Surface }
        $p.NameLabel.ForeColor = if ($on -or -not $multi) { [Palette]::TextBright } else { [Palette]::Muted }
    }
    if ($sessList) { $sessList.Invalidate() }
    if ($focus) { Focus-Pane $pane }
}

function Update-TabTitle($tab) {
    $tab.Strip.Text    = (@($tab.Panes | ForEach-Object { $_.Project.Name }) -join '  |  ')
    $tab.Strip.ToolTip = (@($tab.Panes | ForEach-Object { $_.Project.Path }) -join "`n")
    $tab.Strip.Avatars = [string[]]@($tab.Panes | ForEach-Object { $_.Project.Name })
    $strip.Invalidate()
    Update-OpenMarks
}

# Projects with an open session get a green dot in the project list; the Open sessions view and the
# status bar follow along.
$script:OpenPaths = @{}
function Update-OpenMarks {
    $script:OpenPaths = @{}
    foreach ($p in (Get-AllPanes)) { $script:OpenPaths[$p.Project.Path] = $true }
    $lv.Invalidate()
    Update-SessionList
    Update-StatusItems
}

function Fit-Pane($pane) {
    if (-not $pane -or -not [ConsoleDock]::IsWindow($pane.Hwnd)) { return }
    $r = $pane.View.ClientRectangle
    [ConsoleDock]::Fit($pane.Hwnd, $ConsolePad.Left, $ConsolePad.Top,
        $r.Width - $ConsolePad.Left - $ConsolePad.Right, $r.Height - $ConsolePad.Top - $ConsolePad.Bottom)
}

function Focus-Pane($pane) {
    if (-not $pane) { return }
    if ($pane.Mode -eq 'chat') { $pane.Chat.FocusInput() }
    elseif ([ConsoleDock]::IsWindow($pane.Hwnd)) { [void][ConsoleDock]::SetFocus($pane.Hwnd) }
}

# Ask the console to close (sends CTRL_CLOSE to claude); the timer removes the pane once it exits.
function Close-Pane($pane) {
    if (-not $pane -or $pane.Closing) { return }
    $pane.Closing = (Get-Date).AddSeconds(3)
    $pane.NameLabel.Text = "$($pane.Project.Name) (closing$Ell)"
    $sessList.Invalidate()
    if ($pane.Mode -eq 'chat') { $pane.Chat.Shutdown(); return }   # Update-Sessions removes the pane once claude exits
    if ($pane.Hwnd -eq [IntPtr]::Zero) {   # still starting: nothing to ask yet
        if (-not $pane.Proc.HasExited) { & taskkill.exe /T /F /PID $pane.Proc.Id 2>&1 | Out-Null }
        return
    }
    [void][ConsoleDock]::PostMessage($pane.Hwnd, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)   # WM_CLOSE
}

function Close-Tab($tab) {
    if (-not $tab -or $tab.IsHome) { return }
    foreach ($p in $tab.Panes.ToArray()) { Close-Pane $p }
}

# Clicking into a console makes its pane the active one and gives it keyboard focus.
function Activate-PaneAt($hwnd) {
    foreach ($p in (Get-SelectedTab).Panes) {
        # a chat is our own window: activate its pane but leave the focus where the click put it
        if ($p.Mode -eq 'chat') { if ([UiNative]::IsChild($p.View.Handle, $hwnd)) { Set-ActivePane $p $false; return } }
        elseif ($p.Hwnd -eq $hwnd -or [UiNative]::IsChild($p.Hwnd, $hwnd)) { Set-ActivePane $p $true; return }
    }
}

# Polls sessions: drop panes whose console has exited, force-kill ones that ignore WM_CLOSE.
# Also lets Ctrl+Arrow through to the console unless the current tab is split.
function Update-Sessions {
    if ($script:Keys) { $script:Keys.PaneKeys = ((Get-SelectedTab).Panes.Count -gt 1) }
    foreach ($pane in (Get-AllPanes)) {
        if ($pane.Mode -eq 'chat') {   # a chat stays open when claude exits (sending starts it again) until it's closed
            if ($pane.Closing -and (-not $pane.Chat.Running -or (Get-Date) -gt $pane.Closing)) { $pane.Chat.Kill(); Remove-Pane $pane }
            continue
        }
        $starting = ($pane.Hwnd -eq [IntPtr]::Zero) -and -not $pane.Failed -and -not $pane.Closing   # $dockTimer reports those
        if ($pane.Proc.HasExited -and -not $starting) {
            Remove-Pane $pane
        } elseif ($pane.Fresh) {
            $pane.Fresh = $false   # first tick after docking: re-fit so conhost paints
            Fit-Pane $pane
        } elseif ($pane.Closing -and (Get-Date) -gt $pane.Closing) {
            & taskkill.exe /T /F /PID $pane.Proc.Id 2>&1 | Out-Null
        } elseif ($pane.Hwnd -ne [IntPtr]::Zero -and $pane.Tab -eq (Get-SelectedTab) -and $form.WindowState -ne 'Minimized') {
            # a docked conhost sometimes leaves in-place updates unpainted (e.g. Claude's input box and
            # status line) until something like a selection repaints it, so keep the visible ones fresh
            [ConsoleDock]::Invalidate($pane.Hwnd)
        }
    }
    if ($script:SavePending) { $script:SavePending = $false; Save-Config }
    if ($script:FailedStarts) {
        $names = $script:FailedStarts -join ', '
        $script:FailedStarts = @()   # cleared first: the timer keeps ticking behind the message box
        [System.Windows.Forms.MessageBox]::Show("Could not start a console for $names.", 'Agent Tabs', 'OK', 'Error') | Out-Null
    }
}

# ---------------------------------------------------------------- session restore
# A tab's layout is saved as a tree: a leaf is @{ path; mode; session }, a split is @{ split; ratio; a; b } (a = left/top).
# session is the pane's conversation, which it continues when reopened.

function Get-Layout($ctl, $tab) {
    if ($ctl -is [System.Windows.Forms.SplitContainer]) {
        $len = if ($ctl.Orientation -eq 'Vertical') { $ctl.Width } else { $ctl.Height }
        return @{
            split = "$($ctl.Orientation)"
            ratio = [Math]::Round($ctl.SplitterDistance / [Math]::Max(1, $len - $ctl.SplitterWidth), 3)
            a     = (Get-Layout $ctl.Panel1.Controls[0] $tab)
            b     = (Get-Layout $ctl.Panel2.Controls[0] $tab)
        }
    }
    $pane = $tab.Panes | Where-Object { $_.Frame -eq $ctl } | Select-Object -First 1
    return @{ path = $pane.Project.Path; mode = $pane.Mode; session = (Get-PaneSessionId $pane) }
}

function Save-Session {
    $tabs = @(Get-SessionTabs | Where-Object { $_.Body.Controls.Count -gt 0 } | ForEach-Object {
        @{ layout = (Get-Layout $_.Body.Controls[0] $_); active = (Get-ActivePane $_).Project.Path }
    })
    $script:Config.session = @{ tabs = $tabs; selected = $strip.SelectedIndex }
}

function Get-ProjectAt($path) {
    if (-not $path -or -not (Test-Path -LiteralPath $path -PathType Container)) { return $null }
    $p = $script:AllProjects | Where-Object { $_.Path -eq $path } | Select-Object -First 1
    if ($p) { return $p }
    return [pscustomobject]@{ Name = (Split-Path $path -Leaf); Path = $path; Source = 'Pinned' }   # since removed from the list
}

# Saved tree -> tree of projects, dropping folders that no longer exist ($null if none are left).
function Resolve-Layout($node) {
    if (-not $node) { return $null }
    if ($node.split) {
        $a = Resolve-Layout $node.a
        $b = Resolve-Layout $node.b
        if (-not $a) { return $b }
        if (-not $b) { return $a }
        $ratio = [Math]::Min(0.95, [Math]::Max(0.05, [double]$node.ratio))
        return @{ split = "$($node.split)"; ratio = $ratio; a = $a; b = $b }
    }
    $p = Get-ProjectAt $node.path
    if ($p) { return @{ proj = $p; mode = $node.mode; session = $node.session } }   # no mode (saved by an older version): the Chat view setting
    return $null
}

function Get-FirstLeaf($node) {
    while ($node.split) { $node = $node.a }
    return $node
}

# Grows $pane (already showing the tree's first project) into the tree; returns the tree as actually built.
function Build-Layout($node, $pane) {
    if (-not $node.split) { return $node }
    $leaf = Get-FirstLeaf $node.b
    $new = Split-Pane $pane $node.split $leaf.proj $leaf.mode $leaf.session
    if (-not $new) { return (Build-Layout $node.a $pane) }   # that side's console failed to start: leave it out
    $a = Build-Layout $node.a $pane
    $b = Build-Layout $node.b $new
    return @{ split = $node.split; ratio = $node.ratio; a = $a; b = $b }
}

function Set-LayoutRatios($ctl, $node) {
    if (-not $node.split -or -not ($ctl -is [System.Windows.Forms.SplitContainer])) { return }
    $len = if ($ctl.Orientation -eq 'Vertical') { $ctl.Width } else { $ctl.Height }
    try { $ctl.SplitterDistance = [int](($len - $ctl.SplitterWidth) * $node.ratio) } catch { }
    Set-LayoutRatios $ctl.Panel1.Controls[0] $node.a
    Set-LayoutRatios $ctl.Panel2.Controls[0] $node.b
}

function Restore-Session {
    $s = $script:Config.session
    if (-not $chkReopen.Checked -or -not $s -or @($s.tabs).Count -eq 0) { return }
    $script:Restoring = $true
    try {
        foreach ($t in @($s.tabs)) {
            $node = Resolve-Layout $t.layout
            if (-not $node) { continue }
            $lblStatus.Text = "Reopening tabs from last time$Ell"
            $leaf = Get-FirstLeaf $node
            $first = Open-InNewTab $leaf.proj $leaf.mode $leaf.session
            if (-not $first) { continue }
            $tab = $first.Tab
            $built = Build-Layout $node $first
            Set-LayoutRatios $tab.Body.Controls[0] $built
            foreach ($p in $tab.Panes) { Fit-Pane $p }
            $active = $tab.Panes | Where-Object { $_.Project.Path -eq $t.active } | Select-Object -First 1
            Set-ActivePane $(if ($active) { $active } else { $first }) $false
        }
    } finally {
        $script:Restoring = $false
    }
    $i = [int]$s.selected
    Select-Tab $(if ($i -gt 0 -and $i -lt $strip.Tabs.Count) { $strip.Tabs[$i].Tag } else { $homeTab })
    Refresh-List   # puts the usual status line back
}

# Handles "open <folder>" from a second launch (see OpenPipe); returns the reply line.
function Invoke-OpenRequest($request) {
    if ($request -notmatch '^open (.+)$') { return "error Unknown request: $request" }
    $path = $Matches[1]
    if (-not (Test-Path -LiteralPath $path -PathType Container)) { return "error Folder not found: $path" }
    Reload-Projects   # so a folder just created under a root folder is listed too
    $proj = Get-ProjectAt $path
    if ($chkExternal.Checked) { Open-External @($proj) -Tabs }
    elseif (-not (Open-InNewTab $proj)) { return "error Could not start a session for $($proj.Name)" }
    Update-RecentOrder
    $how = if ($chkRemote.Checked) { ' with Remote Control' } else { '' }
    return "ok Opened $($proj.Name)$how"
}

# ---------------------------------------------------------------- window placement
function Restore-WindowPlacement {
    $w = $script:Config.window
    if (-not $w -or [int]$w.w -lt $form.MinimumSize.Width -or [int]$w.h -lt $form.MinimumSize.Height) { return }
    $r = New-Object System.Drawing.Rectangle([int]$w.x, [int]$w.y, [int]$w.w, [int]$w.h)
    # only if enough of the title bar is on a screen that's still connected
    $bar = New-Object System.Drawing.Rectangle($r.X, $r.Y, $r.Width, 40)
    $onScreen = [System.Windows.Forms.Screen]::AllScreens | Where-Object {
        $hit = [System.Drawing.Rectangle]::Intersect($_.WorkingArea, $bar)
        $hit.Width -ge 120 -and $hit.Height -ge 20
    }
    if (-not $onScreen) { return }
    $form.StartPosition = 'Manual'
    $form.Bounds = $r
    if ($w.max) { $form.WindowState = 'Maximized'; $script:WasMaximized = $true }
}

function Save-WindowPlacement {
    $b = if ($form.WindowState -eq 'Normal') { $form.Bounds } else { $form.RestoreBounds }
    $script:Config.window = @{ x = $b.X; y = $b.Y; w = $b.Width; h = $b.Height; max = [bool]$script:WasMaximized }
}

# ---------------------------------------------------------------- actions
function Pick-Folder($desc) {
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = $desc
    $dlg.ShowNewFolderButton = $false
    if ($dlg.ShowDialog($form) -eq 'OK') { return $dlg.SelectedPath }
    return $null
}

function Fill-PickList($lb, $q, $default) {
    $lb.BeginUpdate()
    $lb.Items.Clear()
    foreach ($p in $script:AllProjects) { if (Test-ProjectMatch $p $q.Trim()) { [void]$lb.Items.Add($p) } }
    $lb.EndUpdate()
    if ($lb.Items.Count -eq 0) { return }
    $idx = 0
    if ($default) {
        for ($i = 0; $i -lt $lb.Items.Count; $i++) { if ($lb.Items[$i].Path -eq $default.Path) { $idx = $i; break } }
    }
    $lb.SelectedIndex = $idx
}

# Searchable project chooser; returns the chosen project or $null.
function Pick-Project($caption, $default) {
    $dlg = New-Dialog $caption 520 560
    $search = New-SearchBox "Search projects$Ell" 300
    $search.Dock = 'Top'
    $box = $search.Tag
    $gap = New-Object System.Windows.Forms.Panel
    $gap.Dock = 'Top'; $gap.Height = 10

    $lb = New-Object System.Windows.Forms.ListBox
    $lb.Dock = 'Fill'; $lb.BorderStyle = 'None'; $lb.IntegralHeight = $false
    $lb.DrawMode = 'OwnerDrawFixed'; $lb.ItemHeight = 44
    $lb.BackColor = [Palette]::Bg; $lb.ForeColor = [Palette]::Text
    $lb.Add_DrawItem({ param($s, $e) Draw-ProjectItem $e $s.Items })
    $lb.Add_HandleCreated({ [UiNative]::DarkScrollBars($this.Handle) })

    $bar = New-DialogBar
    $bOk = New-Btn 'Open' -Primary
    $bOk.DialogResult = 'OK'; $bOk.Margin = '0,0,0,0'
    $bCancel = New-Btn 'Cancel'
    $bCancel.DialogResult = 'Cancel'
    $bar.Controls.AddRange(@($bOk, $bCancel))

    $dlg.Controls.AddRange(@((New-BorderFrame $lb), $gap, $search, $bar))
    $dlg.AcceptButton = $bOk
    $dlg.CancelButton = $bCancel

    Fill-PickList $lb '' $default
    $box.Add_TextChanged({ Fill-PickList $lb $box.Text $null })
    $box.Add_KeyDown({
        param($s, $e)
        if ($e.KeyCode -eq 'Down' -and $lb.SelectedIndex -lt $lb.Items.Count - 1) { $lb.SelectedIndex = $lb.SelectedIndex + 1; $e.Handled = $true }
        elseif ($e.KeyCode -eq 'Up' -and $lb.SelectedIndex -gt 0) { $lb.SelectedIndex = $lb.SelectedIndex - 1; $e.Handled = $true }
    })
    $lb.Add_DoubleClick({ if ($lb.SelectedItem) { $dlg.DialogResult = 'OK' } })
    $dlg.Add_Shown({ [void]$box.Focus() })

    $result = $null
    if ($dlg.ShowDialog($form) -eq 'OK') { $result = $lb.SelectedItem }
    $dlg.Dispose()
    return $result
}

function Add-Project {
    $p = Pick-Folder 'Select a project folder'
    if (-not $p) { return }
    if ($script:Config.projects -notcontains $p) { $script:Config.projects = @($script:Config.projects) + $p }
    $script:Config.hidden = @($script:Config.hidden | Where-Object { $_ -ne $p })
    Save-Config; Reload-Projects
}

function Remove-Selected {
    $sel = @($lv.SelectedItems)
    if ($sel.Count -eq 0) { return }
    $names = ($sel | ForEach-Object { $_.Tag.Name }) -join ', '
    $ans = [System.Windows.Forms.MessageBox]::Show(
        "Remove from the list?`n`n$names`n`n(Folders on disk are not touched. Projects found through a root folder can be brought back under Root folders.)",
        'Remove', 'YesNo', 'Question')
    if ($ans -ne 'Yes') { return }
    foreach ($it in $sel) {
        $p = $it.Tag
        if ($p.Source -eq 'Pinned') {
            $script:Config.projects = @($script:Config.projects | Where-Object { $_ -ne $p.Path })
        } else {
            $script:Config.hidden = @($script:Config.hidden) + $p.Path
        }
    }
    Save-Config; Reload-Projects
}

function Show-RootsDialog {
    $dlg = New-Dialog 'Root folders' 600 580

    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Dock = 'Top'; $lbl.Height = 28
    $lbl.Text = 'Every subfolder of these folders shows up as a project.'
    $lbl.ForeColor = [Palette]::Muted

    $drawPath = {
        param($s, $e)
        if ($e.Index -lt 0) { return }
        $sel = ($e.State -band [System.Windows.Forms.DrawItemState]::Selected) -ne 0
        $e.Graphics.FillRectangle($(if ($sel) { $script:Brush.Selection } else { $script:Brush.Bg }), $e.Bounds)
        $r = New-Object System.Drawing.Rectangle(($e.Bounds.X + 12), $e.Bounds.Y, ($e.Bounds.Width - 16), $e.Bounds.Height)
        [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, [string]$s.Items[$e.Index], $script:UiFont, $r, [Palette]::Text, $script:CellFormat)
    }
    $lb = New-Object System.Windows.Forms.ListBox
    $lb.Dock = 'Fill'; $lb.BorderStyle = 'None'; $lb.IntegralHeight = $false
    $lb.DrawMode = 'OwnerDrawFixed'; $lb.ItemHeight = 32
    $lb.BackColor = [Palette]::Bg; $lb.ForeColor = [Palette]::Text
    $lb.Add_DrawItem($drawPath)
    $lb.Add_HandleCreated({ [UiNative]::DarkScrollBars($this.Handle) })
    foreach ($r in $script:Config.roots) { [void]$lb.Items.Add($r) }

    # projects hidden with "Remove", which can be brought back from here
    $hidPanel = New-Object System.Windows.Forms.Panel
    $hidPanel.Dock = 'Bottom'; $hidPanel.Height = 200; $hidPanel.Padding = '0,16,0,0'
    $hidLbl = New-Object System.Windows.Forms.Label
    $hidLbl.Dock = 'Top'; $hidLbl.Height = 28; $hidLbl.ForeColor = [Palette]::Muted
    $hid = New-Object System.Windows.Forms.ListBox
    $hid.Dock = 'Fill'; $hid.BorderStyle = 'None'; $hid.IntegralHeight = $false
    $hid.DrawMode = 'OwnerDrawFixed'; $hid.ItemHeight = 32
    $hid.BackColor = [Palette]::Bg; $hid.ForeColor = [Palette]::Text
    $hid.Add_DrawItem($drawPath)
    $hid.Add_HandleCreated({ [UiNative]::DarkScrollBars($this.Handle) })
    foreach ($h in $script:Config.hidden) { [void]$hid.Items.Add([string]$h) }
    $hidBar = New-Object System.Windows.Forms.FlowLayoutPanel
    $hidBar.Dock = 'Bottom'; $hidBar.Height = 44; $hidBar.Padding = '0,8,0,0'
    $hidBar.FlowDirection = 'RightToLeft'; $hidBar.WrapContents = $false
    $bShow = New-Btn 'Show again'
    $bShow.Margin = '0,0,0,0'
    $script:Tip.SetToolTip($bShow, 'Put the selected project back in the list')
    $hidBar.Controls.Add($bShow)
    $setHidLabel = {
        $hidLbl.Text = if ($hid.Items.Count -gt 0) { "Hidden projects ($($hid.Items.Count)) - removed from the list, but still in a root folder." }
                       else { 'Hidden projects: none. Projects you remove from the list show up here.' }
        $bShow.Enabled = $hid.Items.Count -gt 0
    }
    & $setHidLabel
    $bShow.Add_Click({
        if ($hid.SelectedItem) { $hid.Items.Remove($hid.SelectedItem) }
        elseif ($hid.Items.Count -gt 0) { $hid.Items.RemoveAt(0) }
        & $setHidLabel
    })
    $hid.Add_DoubleClick({ if ($hid.SelectedItem) { $hid.Items.Remove($hid.SelectedItem); & $setHidLabel } })
    $hidPanel.Controls.AddRange(@((New-BorderFrame $hid), $hidLbl, $hidBar))

    $bar = New-DialogBar
    $bOk = New-Btn 'Save' -Primary
    $bOk.DialogResult = 'OK'; $bOk.Margin = '0,0,0,0'
    $bCancel = New-Btn 'Cancel'
    $bCancel.DialogResult = 'Cancel'; $bCancel.Margin = '0,0,24,0'
    $bDel = New-Btn 'Remove'
    $bDel.Add_Click({ if ($lb.SelectedItem) { $lb.Items.Remove($lb.SelectedItem) } })
    $bAdd = New-Btn "Add folder$Ell"
    $bAdd.Add_Click({
        $p = Pick-Folder 'Select a root folder (e.g. C:\work)'
        if ($p -and -not $lb.Items.Contains($p)) { [void]$lb.Items.Add($p) }
    })
    $bar.Controls.AddRange(@($bOk, $bCancel, $bDel, $bAdd))

    $dlg.Controls.AddRange(@((New-BorderFrame $lb), $lbl, $hidPanel, $bar))
    $dlg.AcceptButton = $bOk
    $dlg.CancelButton = $bCancel

    if ($dlg.ShowDialog($form) -eq 'OK') {
        $script:Config.roots  = @($lb.Items | ForEach-Object { [string]$_ })
        $script:Config.hidden = @($hid.Items | ForEach-Object { [string]$_ })
        Save-Config; Reload-Projects
    }
    $dlg.Dispose()
}

# ---------------------------------------------------------------- UI
# IDE layout: activity bar | side bar (Projects / Open sessions / Settings) | editor area (tab strip over
# the tabs), with a status bar along the bottom. The first tab is a Welcome page.
$form = New-Object System.Windows.Forms.Form
$form.Text = 'Agent Tabs'
$form.Size = New-Object System.Drawing.Size(1280, 800)
$form.MinimumSize = New-Object System.Drawing.Size(800, 480)
$form.StartPosition = 'CenterScreen'
$form.Font = $script:UiFont
$form.BackColor = [Palette]::Bg
$form.ForeColor = [Palette]::Text
$form.KeyPreview = $true
$form.Icon = [System.Drawing.Icon]::FromHandle(([Glyphs]::AppIcon(32)).GetHicon())
$form.Add_HandleCreated({ [UiNative]::DarkTitleBar($this.Handle, [Palette]::Surface) })
# remembered across a minimize, so closing from the taskbar keeps a maximized window maximized
$form.Add_Resize({ if ($this.WindowState -ne 'Minimized') { $script:WasMaximized = ($this.WindowState -eq 'Maximized') } })

function Enable-DoubleBuffer($c) {
    $c.GetType().GetProperty('DoubleBuffered', [System.Reflection.BindingFlags]'NonPublic, Instance').SetValue($c, $true, $null)
}

function Set-DarkScrollBars($c) { $c.Add_HandleCreated({ [UiNative]::DarkScrollBars($this.Handle) }) }

function New-Label($text, $font, $color, $x, $y) {
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $text; $l.Font = $font; $l.ForeColor = $color; $l.AutoSize = $true
    $l.BackColor = [System.Drawing.Color]::Transparent
    $l.Location = New-Object System.Drawing.Point($x, $y)
    return $l
}

# A link that runs $action with $arg when clicked.
function New-Link($text, $x, $y, $arg, $action) {
    $l = New-Object System.Windows.Forms.LinkLabel
    $l.Text = $text; $l.AutoSize = $true; $l.Font = $script:UiFont
    $l.Location = New-Object System.Drawing.Point($x, $y)
    $l.LinkColor = [Palette]::Link; $l.ActiveLinkColor = [Palette]::Link; $l.VisitedLinkColor = [Palette]::Link
    $l.LinkBehavior = 'HoverUnderline'
    $l.BackColor = [System.Drawing.Color]::Transparent
    $l.Tag = @{ Arg = $arg; Action = $action }
    $l.Add_LinkClicked({ & $this.Tag.Action $this.Tag.Arg })
    return $l
}

# ---- editor area: the tab strip over the tab bodies
$editor = New-Object System.Windows.Forms.Panel
$editor.Dock = 'Fill'; $editor.BackColor = [Palette]::Bg

# tab strip: "Welcome" home tab + one tab per workspace of embedded sessions
$strip = New-Object TabStripControl
$strip.Dock = 'Top'; $strip.Height = 35; $strip.Font = $script:UiFont

$content = New-Object System.Windows.Forms.Panel
$content.Dock = 'Fill'; $content.BackColor = [Palette]::Bg
$editor.Controls.Add($content)
$editor.Controls.Add($strip)

# ---- welcome page (the first tab): start actions, recent projects, shortcuts
$homePanel = New-Object System.Windows.Forms.Panel
$homePanel.Dock = 'Fill'; $homePanel.BackColor = [Palette]::Bg; $homePanel.AutoScroll = $true
$welcome = New-Object System.Windows.Forms.Panel
$welcome.Size = New-Object System.Drawing.Size(760, 470); $welcome.BackColor = [Palette]::Bg
$homePanel.Controls.Add($welcome)
foreach ($c in @($homePanel, $welcome)) { Enable-DoubleBuffer $c }
Set-DarkScrollBars $homePanel

function Center-Welcome {
    $x = [Math]::Max(32, [int](($homePanel.ClientSize.Width - $welcome.Width) / 2))
    $y = [Math]::Max(24, [int](($homePanel.ClientSize.Height - $welcome.Height) / 2.5))
    $welcome.Location = New-Object System.Drawing.Point($x, $y)
}
$homePanel.Add_Resize({ Center-Welcome })

$wLogo = New-Object System.Windows.Forms.PictureBox
$wLogo.Size = New-Object System.Drawing.Size(52, 52)
$wLogo.Location = New-Object System.Drawing.Point(0, 4)
$wLogo.Image = [Glyphs]::AppIcon(52)
$welcome.Controls.Add($wLogo)
$welcome.Controls.Add((New-Label 'Agent Tabs' $script:TitleFont ([Palette]::TextBright) 64 0))
$welcome.Controls.Add((New-Label 'Claude Code in your projects, side by side' $script:H2Font ([Palette]::Muted) 70 46))

$welcome.Controls.Add((New-Label 'Start' $script:H2Font ([Palette]::TextBright) 0 106))
$startLinks = @(
    @("Open a project$Ell", { $p = Pick-Project 'Open in new tab' $null; if ($p) { Open-Project $p } }),
    @("Add a project folder$Ell", { Add-Project }),
    @("Choose root folders$Ell", { Show-RootsDialog }),
    @('Settings', { Show-SideView 'settings' })
)
for ($i = 0; $i -lt $startLinks.Count; $i++) {
    $welcome.Controls.Add((New-Link $startLinks[$i][0] 0 (140 + 26 * $i) $null $startLinks[$i][1]))
}

$welcome.Controls.Add((New-Label 'Recent' $script:H2Font ([Palette]::TextBright) 0 262))
$recentHost = New-Object System.Windows.Forms.Panel
$recentHost.Location = New-Object System.Drawing.Point(0, 296)
$recentHost.Size = New-Object System.Drawing.Size(380, 170)
$recentHost.BackColor = [System.Drawing.Color]::Transparent
$welcome.Controls.Add($recentHost)

$welcome.Controls.Add((New-Label 'Keyboard shortcuts' $script:H2Font ([Palette]::TextBright) 420 106))
$keys = @(
    @('Enter', 'Open the selected project'),
    @('Ctrl+Enter', 'Open selected side by side'),
    @('Ctrl+T', 'Open a project in a new tab'),
    @('Ctrl+Tab', 'Next / previous tab'),
    @("Ctrl+1 $Ell Ctrl+9", 'Go to a tab'),
    @('Ctrl+Arrow keys', 'Move between panes'),
    @('Ctrl+W', 'Close the pane'),
    @('Ctrl+B', 'Show or hide the side bar')
)
for ($i = 0; $i -lt $keys.Count; $i++) {
    $welcome.Controls.Add((New-Label $keys[$i][0] $script:UiFont ([Palette]::Text) 420 (140 + 26 * $i)))
    $welcome.Controls.Add((New-Label $keys[$i][1] $script:UiFont ([Palette]::Muted) 560 (140 + 26 * $i)))
}

function Open-Project($p) {
    if ($chkExternal.Checked) { Open-External @($p) -Tabs } else { [void](Open-InNewTab $p) }
    Update-RecentOrder
}

# The Recent list is rebuilt on a zero-delay timer: it may be asked for from a click on one of its own
# links, which mustn't be disposed while its click is still being handled.
$welcomeTimer = New-Object System.Windows.Forms.Timer
$welcomeTimer.Interval = 1
$welcomeTimer.Add_Tick({ $this.Stop(); Build-Welcome })
function Update-Welcome { $welcomeTimer.Stop(); $welcomeTimer.Start() }

function Build-Welcome {
    $recentHost.SuspendLayout()
    foreach ($c in @($recentHost.Controls)) { $c.Dispose() }
    $y = 0
    foreach ($path in @($script:Config.recent)) {
        if ($y -ge $RecentTop * 26) { break }
        $p = $script:AllProjects | Where-Object { $_.Path -eq $path } | Select-Object -First 1
        if (-not $p) { continue }
        $l = New-Link $p.Name 0 $y $p { param($proj) Open-Project $proj }
        $recentHost.Controls.Add($l)
        $d = New-Label $p.Path $script:UiFont ([Palette]::Faint) ($l.PreferredWidth + 10) $y
        $d.AutoSize = $false; $d.AutoEllipsis = $true
        $d.Size = New-Object System.Drawing.Size([Math]::Max(10, $recentHost.Width - $d.Left), 20)
        $recentHost.Controls.Add($d)
        $y += 26
    }
    if ($y -eq 0) { $recentHost.Controls.Add((New-Label 'Projects you open show up here.' $script:UiFont ([Palette]::Muted) 0 0)) }
    $recentHost.ResumeLayout()
}

# ---- side bar: one view at a time, chosen in the activity bar
$sideBar = New-Object System.Windows.Forms.Panel
$sideBar.Dock = 'Left'; $sideBar.Width = 280; $sideBar.BackColor = [Palette]::Surface
$sw = [int]$script:Config.sidebar.width
if ($sw -ge 170 -and $sw -le 900) { $sideBar.Width = $sw }

# View title ("PROJECTS") with icon buttons on the right; the header's Tag is the button row.
function New-SideHeader($title) {
    $h = New-Object System.Windows.Forms.Panel
    $h.Dock = 'Top'; $h.Height = 35; $h.BackColor = [Palette]::Surface; $h.Padding = '20,0,6,0'
    $l = New-Object System.Windows.Forms.Label
    $l.Dock = 'Fill'; $l.TextAlign = 'MiddleLeft'; $l.Text = $title.ToUpper()
    $l.Font = $script:CapsFont; $l.ForeColor = [Palette]::Text
    $acts = New-Object System.Windows.Forms.FlowLayoutPanel
    $acts.Dock = 'Right'; $acts.AutoSize = $true; $acts.WrapContents = $false
    $acts.Padding = '0,5,0,0'; $acts.BackColor = [Palette]::Surface
    $h.Controls.AddRange(@($l, $acts))
    $h.Tag = $acts
    return $h
}

function New-SideAction($header, $glyph, $tip, $onClick) {
    $b = New-Object GlyphButton
    $b.Glyph = $glyph; $b.Margin = '0,0,0,0'
    $script:Tip.SetToolTip($b, $tip)
    $b.Add_Click($onClick)
    $header.Tag.Controls.Add($b)
    return $b
}

# -- Projects view
$viewProjects = New-Object System.Windows.Forms.Panel
$viewProjects.Dock = 'Fill'; $viewProjects.BackColor = [Palette]::Surface
$hProj = New-SideHeader 'Projects'
[void](New-SideAction $hProj 'Add' "Add a project folder$Ell" { Add-Project })
[void](New-SideAction $hProj 'Folder' "Root folders$Ell (their subfolders are listed as projects; also brings back hidden projects)" { Show-RootsDialog })
[void](New-SideAction $hProj 'Refresh' 'Rescan root folders (F5)' { Reload-Projects })
[void](New-SideAction $hProj 'More' 'More actions' { $menu.Show($this, (New-Object System.Drawing.Point(0, $this.Height))) })

$searchHost = New-Object System.Windows.Forms.Panel
$searchHost.Dock = 'Top'; $searchHost.Height = 40; $searchHost.Padding = '12,0,12,8'; $searchHost.BackColor = [Palette]::Surface
$searchWrap = New-SearchBox "Search projects$Ell" 200
$searchWrap.Dock = 'Fill'
$txtSearch = $searchWrap.Tag
$searchHost.Controls.Add($searchWrap)

$projFooter = New-Object System.Windows.Forms.FlowLayoutPanel
$projFooter.Dock = 'Bottom'; $projFooter.Height = 46; $projFooter.Padding = '12,9,0,0'
$projFooter.WrapContents = $false; $projFooter.BackColor = [Palette]::Surface
$btnOpen = New-Btn 'Open' -Primary
$btnSide = New-Btn 'Open side by side'
$btnSide.Enabled = $false
$script:Tip.SetToolTip($btnOpen, 'Open each selected project in its own tab (Enter)')
$script:Tip.SetToolTip($btnSide, 'Open the selected projects together in one split tab (Ctrl+Enter)')
$projFooter.Controls.AddRange(@($btnOpen, $btnSide))

# project list (owner-drawn): badge, name, source; a green dot marks an open session
$lv = New-Object System.Windows.Forms.ListView
$lv.Dock = 'Fill'
$lv.View = 'Details'
$lv.FullRowSelect = $true
$lv.MultiSelect = $true
$lv.HideSelection = $false
$lv.OwnerDraw = $true
$lv.BorderStyle = 'None'
$lv.HeaderStyle = 'None'
$lv.ShowItemToolTips = $true
$lv.BackColor = [Palette]::Surface
$lv.ForeColor = [Palette]::Text
Enable-DoubleBuffer $lv
Set-DarkScrollBars $lv
$rowHeight = New-Object System.Windows.Forms.ImageList   # only sets the row height
$rowHeight.ImageSize = New-Object System.Drawing.Size(1, 26)
$lv.SmallImageList = $rowHeight
[void]$lv.Columns.Add('Project', 240)

function Fit-Columns { $lv.Columns[0].Width = [Math]::Max(60, $lv.ClientSize.Width - 1) }

$lv.Add_DrawSubItem({
    param($s, $e)
    if ($e.ColumnIndex -ne 0) { return }
    $b = $e.Bounds
    $g = $e.Graphics
    $p = $e.Item.Tag
    $sel = $e.Item.Selected
    $brush = if ($sel) { if ($lv.Focused) { $script:Brush.Selection } else { $script:Brush.SelectionDim } }
             elseif ($e.ItemIndex -eq $script:HotRow) { $script:Brush.Hover }
             else { $script:Brush.Surface }
    $g.FillRectangle($brush, $b)
    if ($sel -and $lv.Focused) { $g.DrawRectangle($script:FocusPen, $b.X, $b.Y, $b.Width - 1, $b.Height - 1) }
    [Glyphs]::DrawAvatar($g, $p.Name, (New-Object System.Drawing.Rectangle(($b.X + 16), ($b.Y + 5), 16, 16)), [System.Drawing.Color]::Transparent, $false)
    $right = 22   # room for the running dot
    if ($script:OpenPaths.ContainsKey($p.Path)) {
        $g.SmoothingMode = 'AntiAlias'
        $g.FillEllipse($script:Brush.Running, ($b.Right - 16), ($b.Y + ($b.Height - 7) / 2), 7, 7)
        $g.SmoothingMode = 'None'
    }
    $nameX = $b.X + 40
    $srcW = [System.Windows.Forms.TextRenderer]::MeasureText($p.Source, $script:SmallFont).Width
    $showSrc = ($b.Right - $right - $srcW - $nameX) -gt 90   # only when the name keeps enough room
    $nameW = $b.Right - $right - $nameX - $(if ($showSrc) { $srcW + 6 } else { 0 })
    $nameColor = if ($sel -and $lv.Focused) { [Palette]::TextBright } else { [Palette]::Text }
    [System.Windows.Forms.TextRenderer]::DrawText($g, $p.Name, $script:UiFont,
        (New-Object System.Drawing.Rectangle($nameX, $b.Y, $nameW, $b.Height)), $nameColor, $script:CellFormat)
    if ($showSrc) {
        [System.Windows.Forms.TextRenderer]::DrawText($g, $p.Source, $script:SmallFont,
            (New-Object System.Drawing.Rectangle(($b.Right - $right - $srcW), $b.Y, $srcW, $b.Height)), [Palette]::Faint, $script:CellFormat)
    }
    if ($e.ItemIndex -eq $script:RecentEnd) { $g.DrawLine($script:BorderPen, $b.Left + 12, $b.Bottom - 1, $b.Right - 12, $b.Bottom - 1) }
})
# hover highlight
$script:HotRow = -1
function Set-HotRow($i) {
    $old = $script:HotRow
    $script:HotRow = $i
    foreach ($k in @($old, $i)) {
        if ($k -ge 0 -and $k -lt $lv.Items.Count) { $lv.Invalidate($lv.Items[$k].Bounds) }
    }
}
$lv.Add_MouseMove({
    param($s, $e)
    $it = $lv.GetItemAt(4, $e.Y)
    $i = if ($it) { $it.Index } else { -1 }
    if ($i -ne $script:HotRow) { Set-HotRow $i }
})
$lv.Add_MouseLeave({ Set-HotRow -1 })
$lv.Add_GotFocus({ $lv.Invalidate() })
$lv.Add_LostFocus({ $lv.Invalidate() })
$lv.Add_ClientSizeChanged({ Fit-Columns })
$lv.Add_SelectedIndexChanged({ $btnSide.Enabled = (@($lv.SelectedItems).Count -ge 2) })

$viewProjects.Controls.AddRange(@($lv, $projFooter, $searchHost, $hProj))

# -- Open sessions view: every pane of every tab; a click goes to it
$viewSessions = New-Object System.Windows.Forms.Panel
$viewSessions.Dock = 'Fill'; $viewSessions.BackColor = [Palette]::Surface
$hSess = New-SideHeader 'Open sessions'
[void](New-SideAction $hSess 'Add' 'Open a project in a new tab (Ctrl+T)' {
    $p = Pick-Project 'Open in new tab' $null
    if ($p) { Open-Project $p }
})
$sessEmpty = New-Object System.Windows.Forms.Label
$sessEmpty.Dock = 'Top'; $sessEmpty.Height = 48; $sessEmpty.Padding = '20,6,12,0'
$sessEmpty.ForeColor = [Palette]::Muted
$sessEmpty.Text = 'No open sessions. Open a project from the Projects view.'
$sessList = New-Object System.Windows.Forms.ListBox
$sessList.Dock = 'Fill'; $sessList.BorderStyle = 'None'; $sessList.IntegralHeight = $false
$sessList.DrawMode = 'OwnerDrawFixed'; $sessList.ItemHeight = 26; $sessList.SelectionMode = 'None'
$sessList.BackColor = [Palette]::Surface; $sessList.ForeColor = [Palette]::Text
Enable-DoubleBuffer $sessList
Set-DarkScrollBars $sessList
$script:SessHot = -1

function Update-SessionList {
    $sessList.BeginUpdate()
    $sessList.Items.Clear()
    $tabs = @(Get-SessionTabs)
    for ($i = 0; $i -lt $tabs.Count; $i++) {
        $t = $tabs[$i]
        $grouped = $t.Panes.Count -gt 1
        if ($grouped) { [void]$sessList.Items.Add([pscustomobject]@{ Tab = $t; Pane = $null; Indent = $false; Label = "Tab $($i + 2)  $Mid  $($t.Panes.Count) panes" }) }
        foreach ($p in $t.Panes) { [void]$sessList.Items.Add([pscustomobject]@{ Tab = $t; Pane = $p; Indent = $grouped; Label = '' }) }
    }
    $sessList.EndUpdate()
    $n = @(Get-AllPanes).Count
    $sessEmpty.Visible = ($n -eq 0)
    $actSessions.Badge = $n
}

$sessList.Add_DrawItem({
    param($s, $e)
    if ($e.Index -lt 0 -or $e.Index -ge $s.Items.Count) { return }
    $it = $s.Items[$e.Index]
    $b = $e.Bounds
    $g = $e.Graphics
    $cur = Get-SelectedTab
    $active = $it.Pane -and $it.Tab -eq $cur -and (Get-ActivePane $cur) -eq $it.Pane
    $g.FillRectangle($(if ($active) { $script:Brush.SelectionDim } elseif ($e.Index -eq $script:SessHot) { $script:Brush.Hover } else { $script:Brush.Surface }), $b)
    if (-not $it.Pane) {
        $r = New-Object System.Drawing.Rectangle(($b.X + 20), $b.Y, ($b.Width - 26), $b.Height)
        [System.Windows.Forms.TextRenderer]::DrawText($g, $it.Label.ToUpper(), $script:CapsFont, $r, [Palette]::Muted, $script:CellFormat)
        return
    }
    $x = $b.X + $(if ($it.Indent) { 30 } else { 16 })
    [Glyphs]::DrawAvatar($g, $it.Pane.Project.Name, (New-Object System.Drawing.Rectangle($x, ($b.Y + 5), 16, 16)), [System.Drawing.Color]::Transparent, $false)
    $state = if ($it.Pane.Closing) { "closing$Ell" }
             elseif ($it.Pane.Mode -eq 'chat') { if ($it.Pane.Chat.Busy) { "working$Ell" } else { 'chat' } }
             elseif ($it.Pane.Hwnd -eq [IntPtr]::Zero) { "starting$Ell" } else { '' }
    $stateW = if ($state) { [System.Windows.Forms.TextRenderer]::MeasureText($state, $script:SmallFont).Width } else { 0 }
    $r = New-Object System.Drawing.Rectangle(($x + 24), $b.Y, ($b.Right - $x - 24 - $stateW - 12), $b.Height)
    [System.Windows.Forms.TextRenderer]::DrawText($g, $it.Pane.Project.Name, $script:UiFont, $r, $(if ($active) { [Palette]::TextBright } else { [Palette]::Text }), $script:CellFormat)
    if ($state) {
        $r = New-Object System.Drawing.Rectangle(($b.Right - $stateW - 10), $b.Y, $stateW, $b.Height)
        [System.Windows.Forms.TextRenderer]::DrawText($g, $state, $script:SmallFont, $r, [Palette]::Faint, $script:CellFormat)
    }
})
$sessList.Add_MouseMove({
    param($s, $e)
    $i = $s.IndexFromPoint($e.Location)
    if ($i -ge $s.Items.Count) { $i = -1 }
    if ($i -ne $script:SessHot) { $script:SessHot = $i; $s.Invalidate() }
})
$sessList.Add_MouseLeave({ $script:SessHot = -1; $this.Invalidate() })
$sessList.Add_MouseUp({
    param($s, $e)
    $i = $s.IndexFromPoint($e.Location)
    if ($i -lt 0 -or $i -ge $s.Items.Count) { return }
    $it = $s.Items[$i]
    if ($e.Button -eq 'Left') {
        Select-Tab $it.Tab
        if ($it.Pane) { Set-ActivePane $it.Pane $true }
    } elseif ($e.Button -eq 'Right') {
        if ($it.Pane) { $s.Tag = $it.Pane; $paneMenu.Show($s, $e.Location) }   # the pane menu reads its pane from Tag
        else { $script:MenuTab = $it.Tab; $tabMenu.Show($s, $e.Location) }
    }
})
$viewSessions.Controls.AddRange(@($sessList, $sessEmpty, $hSess))

# -- Settings view: each option with a line saying what it does
$viewSettings = New-Object System.Windows.Forms.Panel
$viewSettings.Dock = 'Fill'; $viewSettings.BackColor = [Palette]::Surface
$hSet = New-SideHeader 'Settings'
$setBody = New-Object System.Windows.Forms.Panel
$setBody.Dock = 'Fill'; $setBody.AutoScroll = $true; $setBody.BackColor = [Palette]::Surface
Enable-DoubleBuffer $setBody
Set-DarkScrollBars $setBody

function New-SettingGroup($title) {
    $row = New-Object System.Windows.Forms.Panel
    $row.Dock = 'Top'; $row.Height = 40; $row.BackColor = [Palette]::Surface
    $row.Controls.Add((New-Label $title $script:BoldFont ([Palette]::TextBright) 18 16))
    return $row
}

function New-SettingRow($chk, $desc) {
    $row = New-Object System.Windows.Forms.Panel
    $row.Dock = 'Top'; $row.Height = 60; $row.BackColor = [Palette]::Surface
    $chk.Location = New-Object System.Drawing.Point(20, 8)
    $chk.ForeColor = [Palette]::Text
    $d = New-Label $desc $script:SmallFont ([Palette]::Muted) 48 32
    $row.Controls.AddRange(@($chk, $d))
    $row.Tag = $d
    $row.Add_Resize({
        $l = $this.Tag
        $l.MaximumSize = New-Object System.Drawing.Size([Math]::Max(80, $this.Width - 64), 0)
        $h = $l.Bottom + 10
        if ($this.Height -ne $h) { $this.Height = $h }
    })
    return $row
}

$chkReopen   = New-Check 'Reopen tabs' ([bool]$script:Config.reopen)
$chkContinue = New-Check 'Resume last chat' ([bool]$script:Config.continue)
$chkRemote   = New-Check 'Remote Control' ([bool]$script:Config.remote)
$chkRun      = New-Check 'Run on open' ([bool]$script:Config.autorun)
$chkChat     = New-Check 'Chat view' ([bool]$script:Config.chat)
$chkExternal = New-Check 'External terminal' ([bool]$script:Config.external)
$chkGlass    = New-Check 'Glass window' ([bool]$script:Config.glass)
$script:StartupCmd = Get-StartWithWindows
$chkStartup  = New-Check 'Start with Windows' ([bool]$script:StartupCmd)

$btnRoots2 = New-Btn "Root folders$Ell"
$btnAdd2   = New-Btn "Add project$Ell"
$btnRoots2.Add_Click({ Show-RootsDialog })
$btnAdd2.Add_Click({ Add-Project })
$projBtns = New-Object System.Windows.Forms.FlowLayoutPanel
$projBtns.Dock = 'Top'; $projBtns.Height = 44; $projBtns.Padding = '20,8,0,0'
$projBtns.WrapContents = $false; $projBtns.BackColor = [Palette]::Surface
$projBtns.Controls.AddRange(@($btnRoots2, $btnAdd2))

$settingRows = @(
    (New-SettingGroup 'Sessions'),
    (New-SettingRow $chkChat 'Open sessions as a chat, like the Claude app, instead of the terminal. The chat/terminal button in each pane''s header switches that pane, keeping the conversation.'),
    (New-SettingRow $chkContinue 'Continue the most recent conversation in each project (claude --continue).'),
    (New-SettingRow $chkRemote 'Start every session with Remote Control on, named after the project, so you can reach it from the Claude app. In a chat, the Remote item under the message box shows the connection and turns it off for that chat.'),
    (New-SettingRow $chkRun "Send /run as each session's first prompt, so Claude starts the project's app as it opens."),
    (New-SettingRow $chkExternal 'Open projects in Windows Terminal instead of inside the launcher.'),
    (New-SettingGroup 'Window'),
    (New-SettingRow $chkStartup 'Open Agent Tabs when you sign in to Windows. With Reopen tabs and Remote Control on, your sessions come back and show up in the Claude app.'),
    (New-SettingRow $chkReopen 'Reopen the tabs and split layout you had open when the launcher was last closed.'),
    (New-SettingRow $chkGlass 'Make the whole window slightly see-through (consoles included).'),
    (New-SettingGroup 'Projects'),
    $projBtns
)
for ($i = $settingRows.Count - 1; $i -ge 0; $i--) { $setBody.Controls.Add($settingRows[$i]) }   # docked Top: the last added is the top one
$viewSettings.Controls.AddRange(@($setBody, $hSet))

$sideBar.Controls.AddRange(@($viewProjects, $viewSessions, $viewSettings))

# sash between the side bar and the editor: drag to resize; lights up on hover
$sash = New-Object System.Windows.Forms.Splitter
$sash.Dock = 'Left'; $sash.Width = 4; $sash.MinSize = 170; $sash.MinExtra = 360
$sash.BackColor = [Palette]::Surface
$sash.Add_Paint({
    param($s, $e)
    if ($s.Tag) { $e.Graphics.FillRectangle($script:Brush.Accent, $s.ClientRectangle) }
    else { $e.Graphics.DrawLine($script:BorderPen, $s.Width - 1, 0, $s.Width - 1, $s.Height) }
})
$sash.Add_MouseEnter({ $this.Tag = $true; $this.Invalidate() })
$sash.Add_MouseLeave({ $this.Tag = $false; $this.Invalidate() })
$sash.Add_SplitterMoved({ $script:SavePending = $true })

# ---- activity bar: picks the side bar's view; clicking the current one hides the side bar
$activityBar = New-Object System.Windows.Forms.Panel
$activityBar.Dock = 'Left'; $activityBar.Width = 48; $activityBar.BackColor = [Palette]::Surface
$actEdge = New-Object System.Windows.Forms.Panel
$actEdge.Dock = 'Right'; $actEdge.Width = 1; $actEdge.BackColor = [Palette]::Border

function New-Activity($glyph, $tip, $view) {
    $a = New-Object ActivityButton
    $a.Glyph = $glyph; $a.Tag = $view; $a.Dock = 'Top'; $a.Height = 48
    $script:Tip.SetToolTip($a, $tip)
    $a.Add_Click({ Show-SideView $this.Tag -Toggle })
    return $a
}
$actProjects = New-Activity 'Files' 'Projects (Ctrl+Shift+E)' 'projects'
$actSessions = New-Activity 'Terminal' 'Open sessions' 'sessions'
$actSettings = New-Activity 'Gear' 'Settings' 'settings'
$actSettings.Dock = 'Bottom'
$activityBar.Controls.AddRange(@($actSettings, $actSessions, $actProjects, $actEdge))
$script:Activities = @($actProjects, $actSessions, $actSettings)

$script:SideView = 'projects'
function Show-SideView($name, [switch]$Toggle) {
    if ($Toggle -and $sideBar.Visible -and $script:SideView -eq $name) { Set-SideBarVisible $false; return }
    $script:SideView = $name
    $viewProjects.Visible = ($name -eq 'projects')
    $viewSessions.Visible = ($name -eq 'sessions')
    $viewSettings.Visible = ($name -eq 'settings')
    Set-SideBarVisible $true
    if ($name -eq 'projects') { [void]$txtSearch.Focus() }
}

function Set-SideBarVisible($on) {
    $sideBar.Visible = $on
    $sash.Visible = $on
    foreach ($a in $script:Activities) { $a.Selected = ($on -and $a.Tag -eq $script:SideView) }
    $script:SavePending = $true
}

# ---- status bar: status text on the left; session count and session options on the right
$statusBar = New-Object System.Windows.Forms.Panel
$statusBar.Dock = 'Bottom'; $statusBar.Height = 24; $statusBar.BackColor = [Palette]::StatusBar

$lblStatus = New-Object System.Windows.Forms.Label
$lblStatus.Dock = 'Fill'; $lblStatus.TextAlign = 'MiddleLeft'; $lblStatus.AutoEllipsis = $true
$lblStatus.Padding = '8,0,0,0'; $lblStatus.ForeColor = [System.Drawing.Color]::White
$lblStatus.BackColor = [System.Drawing.Color]::Transparent

function New-StatusItem($tip, $onClick) {
    $l = New-Object System.Windows.Forms.Label
    $l.Dock = 'Right'; $l.TextAlign = 'MiddleCenter'; $l.Cursor = 'Hand'
    $l.ForeColor = [System.Drawing.Color]::White; $l.BackColor = [System.Drawing.Color]::Transparent
    $l.Add_MouseEnter({ $this.BackColor = [System.Drawing.Color]::FromArgb(40, 255, 255, 255) })
    $l.Add_MouseLeave({ $this.BackColor = [System.Drawing.Color]::Transparent })
    $script:Tip.SetToolTip($l, $tip)
    $l.Add_Click($onClick)
    return $l
}
$lblModes    = New-StatusItem 'Session options - click to change them' { Show-SideView 'settings' }
$lblSessions = New-StatusItem 'Open sessions' { Show-SideView 'sessions' }
$statusBar.Controls.AddRange(@($lblStatus, $lblModes, $lblSessions))

function Update-StatusItems {
    $n = @(Get-AllPanes).Count
    $lblSessions.Text = if ($n -eq 1) { '1 session' } elseif ($n -gt 1) { "$n sessions" } else { 'No sessions' }
    $on = @()
    if ($chkChat.Checked)     { $on += 'Chat' }
    if ($chkContinue.Checked) { $on += 'Resume' }
    if ($chkRemote.Checked)   { $on += 'Remote Control' }
    if ($chkRun.Checked)      { $on += '/run' }
    if ($chkExternal.Checked) { $on += 'External terminal' }
    $lblModes.Text = if ($on.Count -gt 0) { $on -join "  $Mid  " } else { 'Default options' }
    foreach ($l in @($lblSessions, $lblModes)) { $l.Width = [System.Windows.Forms.TextRenderer]::MeasureText($l.Text, $l.Font).Width + 18 }
}

# ---- assemble: docked from the last control added inwards
$form.Controls.AddRange(@($editor, $sash, $sideBar, $activityBar, $statusBar))

$homeTab = [pscustomobject]@{
    IsHome = $true; Body = $homePanel; Active = $null
    Panes  = (New-Object System.Collections.Generic.List[object])
    Strip  = (New-Object StripTab)
}
$homeTab.Strip.Text = 'Welcome'; $homeTab.Strip.Closable = $false; $homeTab.Strip.ToolTip = 'Start, recent projects and shortcuts'
$homeTab.Strip.Home = $true
$homeTab.Strip.Tag = $homeTab
$strip.Tabs.Add($homeTab.Strip)
$script:LastTab = $null
$content.Controls.Add($homePanel)

# side bar as it was left last time
$sv = [string]$script:Config.sidebar.view
Show-SideView $(if ($sv -in 'projects', 'sessions', 'settings') { $sv } else { 'projects' })
if ($script:Config.sidebar.hidden) { Set-SideBarVisible $false }

# right-click menu on the project list
$menu = New-Menu
$miOpen     = $menu.Items.Add('Open')
$miSide     = $menu.Items.Add('Open side by side')
[void]$menu.Items.Add('-')
$miSplitR   = $menu.Items.Add('Split right')
$miSplitD   = $menu.Items.Add('Split down')
[void]$menu.Items.Add('-')
$miExplorer = $menu.Items.Add('Open folder in Explorer')
$miRemove   = $menu.Items.Add('Remove from list')
$miOpen.Font = $script:BoldFont
$miOpen.Add_Click({ Open-Selected })
$miSide.Add_Click({ Open-SideBySide })
$miSplitR.Add_Click({ Split-FromList 'Vertical' })
$miSplitD.Add_Click({ Split-FromList 'Horizontal' })
$miExplorer.Add_Click({ foreach ($it in @($lv.SelectedItems)) { Start-Process explorer.exe -ArgumentList "`"$($it.Tag.Path)`"" } })
$miRemove.Add_Click({ Remove-Selected })
$menu.Add_Opening({
    $miSide.Enabled = (@($lv.SelectedItems).Count -ge 2)
    $t = $script:LastTab
    $ok = $t -and $strip.Tabs.Contains($t.Strip)
    $miSplitR.Enabled = $ok; $miSplitD.Enabled = $ok
    $into = if ($ok) { " into `"$($t.Panes[0].Project.Name)`" tab" } else { ' (open a project first)' }
    $miSplitR.Text = "Split right$into"
    $miSplitD.Text = "Split down$into"
})
$lv.ContextMenuStrip = $menu

# pane menu: the header's "more" button and right-click on a pane header
$paneMenu = New-Menu
$miPaneSplitR = $paneMenu.Items.Add("Split right$Ell")
$miPaneSplitD = $paneMenu.Items.Add("Split down$Ell")
[void]$paneMenu.Items.Add('-')
$miPanePop    = $paneMenu.Items.Add('Pop out to new tab')
$miPaneMove   = New-MenuItem 'Move into tab' $null
[void]$paneMenu.Items.Add($miPaneMove)
[void]$paneMenu.Items.Add('-')
$miPaneMode   = $paneMenu.Items.Add('Switch to terminal')
$miPaneFolder = $paneMenu.Items.Add('Open folder in Explorer')
$miPaneClose  = $paneMenu.Items.Add('Close pane')
$miPaneMode.Add_Click({ Switch-PaneMode $script:MenuPane })
$miPaneSplitR.Add_Click({ Split-Interactive $script:MenuPane 'Vertical' })
$miPaneSplitD.Add_Click({ Split-Interactive $script:MenuPane 'Horizontal' })
$miPanePop.Add_Click({ Pop-OutPane $script:MenuPane })
$miPaneFolder.Add_Click({ Start-Process explorer.exe -ArgumentList "`"$($script:MenuPane.Project.Path)`"" })
$miPaneClose.Add_Click({ Close-Pane $script:MenuPane })
$paneMenu.Add_Opening({
    $script:MenuPane = $paneMenu.SourceControl.Tag
    $miPanePop.Enabled = ($script:MenuPane.Tab.Panes.Count -gt 1)
    $miPaneMode.Text = if ($script:MenuPane.Mode -eq 'chat') { 'Switch to terminal' } else { 'Switch to chat view' }
    Fill-MoveTargets $miPaneMove 'pane' $script:MenuPane $script:MenuPane.Tab
})

# right-click menu on a session tab (acts on that tab's active pane)
$tabMenu = New-Menu
$miTabSplitR = $tabMenu.Items.Add("Split right$Ell")
$miTabSplitD = $tabMenu.Items.Add("Split down$Ell")
$miTabEven   = $tabMenu.Items.Add('Equalize pane sizes')
[void]$tabMenu.Items.Add('-')
$miTabPop    = $tabMenu.Items.Add('Pop out active pane to new tab')
$miTabMerge  = New-MenuItem 'Add to split group' $null
[void]$tabMenu.Items.Add($miTabMerge)
[void]$tabMenu.Items.Add('-')
$miTabFolder = $tabMenu.Items.Add('Open folder in Explorer')
$miTabClose  = $tabMenu.Items.Add('Close tab')
$miTabSplitR.Add_Click({ Split-Interactive (Get-ActivePane $script:MenuTab) 'Vertical' })
$miTabSplitD.Add_Click({ Split-Interactive (Get-ActivePane $script:MenuTab) 'Horizontal' })
$miTabEven.Add_Click({ Even-Panes $script:MenuTab })
$miTabFolder.Add_Click({
    $p = Get-ActivePane $script:MenuTab
    if ($p) { Start-Process explorer.exe -ArgumentList "`"$($p.Project.Path)`"" }
})
$miTabClose.Add_Click({ Close-Tab $script:MenuTab })
$miTabPop.Add_Click({ Pop-OutPane (Get-ActivePane $script:MenuTab) })
$tabMenu.Add_Opening({
    $miTabEven.Enabled = ($script:MenuTab.Panes.Count -gt 1)
    $miTabPop.Enabled  = ($script:MenuTab.Panes.Count -gt 1)
    Fill-MoveTargets $miTabMerge 'tab' $script:MenuTab $script:MenuTab
})

$strip.add_TabSelected({ param($s, $e) Select-Tab $strip.Tabs[$e.Index].Tag })
$strip.add_TabCloseRequested({ param($s, $e) Close-Tab $strip.Tabs[$e.Index].Tag })
$strip.add_TabContextMenu({
    param($s, $e)
    $script:MenuTab = $strip.Tabs[$e.Index].Tag
    if (-not $script:MenuTab.IsHome) { $tabMenu.Show($strip, $e.Location) }
})
# "all tabs" list at the right end of the strip
$tabList = New-Menu
$strip.add_ListClicked({
    param($s, $e)
    while ($tabList.Items.Count -gt 0) { $tabList.Items[0].Dispose() }
    for ($i = 0; $i -lt $strip.Tabs.Count; $i++) {
        $mi = $tabList.Items.Add($strip.Tabs[$i].Text)
        $mi.Tag = $strip.Tabs[$i].Tag
        if ($i -lt 8) { $mi.ShortcutKeyDisplayString = "Ctrl+$($i + 1)" }
        elseif ($i -eq $strip.Tabs.Count - 1) { $mi.ShortcutKeyDisplayString = 'Ctrl+9' }
        if ($i -eq $strip.SelectedIndex) { $mi.Font = $script:BoldFont }
        $mi.Add_Click({ Select-Tab $this.Tag })
    }
    $tabList.Show($strip, $e.Location, [System.Windows.Forms.ToolStripDropDownDirection]::BelowLeft)
})
$strip.add_AddClicked({
    $p = Pick-Project 'Open in new tab' $null
    if ($p) { [void](Open-InNewTab $p) }
})
$form.Add_Activated({
    $t = Get-SelectedTab
    if (-not $t.IsHome) { Focus-Pane (Get-ActivePane $t) }
})

$sessionTimer = New-Object System.Windows.Forms.Timer
$sessionTimer.Interval = 250
$sessionTimer.Add_Tick({ Update-Sessions })
$sessionTimer.Start()
$dockTimer = New-Object System.Windows.Forms.Timer   # runs only while a console is starting
$dockTimer.Interval = 50
$dockTimer.Add_Tick({ Update-PendingConsoles })

# events
$btnOpen.Add_Click({ Open-Selected })
$btnSide.Add_Click({ Open-SideBySide })
$chkReopen.Add_CheckedChanged({ Save-Config })
$chkContinue.Add_CheckedChanged({ Save-Config; Update-StatusItems })
$chkRemote.Add_CheckedChanged({ Save-Config; Update-StatusItems })
$chkRun.Add_CheckedChanged({ Save-Config; Update-StatusItems })
$chkChat.Add_CheckedChanged({ Save-Config; Update-StatusItems })
$chkStartup.Add_CheckedChanged({
    try { Set-StartWithWindows $chkStartup.Checked }
    catch { $lblStatus.Text = "Couldn't change Start with Windows: $_" }
})
# keep the entry pointing at this copy, in case the exe was moved since it was switched on
if ($script:StartupCmd -and $script:StartupCmd -ne (Get-StartupCommand)) { try { Set-StartWithWindows $true } catch { } }
$chkExternal.Add_CheckedChanged({ Save-Config; Update-StatusItems })
$GlassOpacity = 0.94   # lower = more see-through (consoles too)
function Set-GlassWindow { $form.Opacity = if ($chkGlass.Checked) { $GlassOpacity } else { 1.0 } }
$chkGlass.Add_CheckedChanged({ Set-GlassWindow; Save-Config })
Set-GlassWindow
$lv.Add_DoubleClick({ Open-Selected })
$txtSearch.Add_TextChanged({ Refresh-List })

$form.Add_KeyDown({
    param($s, $e)
    # These only arrive while focus is in the launcher itself (not inside a console).
    $tab = Get-SelectedTab
    if ($e.Control -and $e.KeyCode -eq 'W') { Close-Pane (Get-ActivePane $tab); $e.SuppressKeyPress = $true; return }
    if ($e.Control -and $e.KeyCode -eq 'T') {
        $e.SuppressKeyPress = $true
        $p = Pick-Project 'Open in new tab' $null
        if ($p) { [void](Open-InNewTab $p) }
        return
    }
    if ($e.Control -and $e.KeyCode -eq 'B') {   # show / hide the side bar
        $e.SuppressKeyPress = $true
        if ($sideBar.Visible) { Set-SideBarVisible $false } else { Show-SideView $script:SideView }
        return
    }
    if ($e.Control -and $e.Shift -and $e.KeyCode -eq 'E') { $e.SuppressKeyPress = $true; Show-SideView 'projects'; return }
    # the project list's keys: while it (or its search box) has focus, or on the Welcome tab
    $inList = $viewProjects.ContainsFocus -or ($tab.IsHome -and -not $sideBar.ContainsFocus)
    if (-not $inList -or -not $viewProjects.Visible -or -not $sideBar.Visible) { return }
    switch ($e.KeyCode) {
        'Enter'  { if ($e.Control) { Open-SideBySide } else { Open-Selected }; $e.SuppressKeyPress = $true }
        'Escape' { $txtSearch.Clear(); [void]$txtSearch.Focus() }
        'Delete' { if ($lv.Focused) { Remove-Selected } }
        'F5'     { Reload-Projects }
        'Down'   { if ($txtSearch.Focused -and $lv.Items.Count -gt 0) { [void]$lv.Focus(); $e.SuppressKeyPress = $true } }
    }
})

$form.Add_Shown({
    $script:Clicks = New-Object ClickWatcher($form)
    $script:Clicks.add_Clicked({ param($s, $e) Activate-PaneAt $e.Hwnd })
    $script:Keys = New-Object KeyWatcher($form)
    $script:Keys.add_Command({ param($s, $e) Invoke-TabCommand $e.Name })
    # last output line is the reply, in case a helper along the way writes to the pipeline
    [OpenPipe]::Serve($form, [Func[string, string]]{ param($req) [string](@(Invoke-OpenRequest $req)[-1]) })
    Reload-Projects
    Fit-Columns
    Center-Welcome
    Update-SessionList
    Update-StatusItems
    Select-Tab $homeTab
    if (-not $script:HasWT -and $chkExternal.Checked) {
        $lblStatus.Text = 'Windows Terminal (wt.exe) not found - projects will open in separate cmd windows.'
    }
    if ($script:ConfigWarning) { $lblStatus.Text = $script:ConfigWarning }
    Start-TypeCacheWarmer
    # reopen last time's tabs once the window has painted
    $restoreTimer = New-Object System.Windows.Forms.Timer
    $restoreTimer.Interval = 150
    $restoreTimer.Add_Tick({
        $this.Stop(); $this.Dispose()
        Restore-Session
        if ($script:ConfigWarning) { $lblStatus.Text = $script:ConfigWarning }
    })
    $restoreTimer.Start()
})

$form.Add_FormClosing({
    param($s, $e)
    $open = @(Get-AllPanes)
    if ($open.Count -gt 0) {
        $msg = "Close $($open.Count) open Claude session(s)?"
        if ($chkReopen.Checked) { $msg += "`n`nYour tabs will reopen the next time you start the launcher." }
        $ans = [System.Windows.Forms.MessageBox]::Show($msg, 'Agent Tabs', 'YesNo', 'Question')
        if ($ans -ne 'Yes') { $e.Cancel = $true; return }
    }
    Save-Session
    Save-WindowPlacement
    try { Save-Config } catch { }   # never block closing
    if ($open.Count -eq 0) { return }
    $sessionTimer.Stop()
    foreach ($p in $open) { Close-Pane $p }
    $deadline = (Get-Date).AddSeconds(3)
    while ((Get-Date) -lt $deadline -and @($open | Where-Object { -not (Test-PaneExited $_) }).Count -gt 0) {
        [System.Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 50
    }
    foreach ($p in $open) {
        if ($p.Mode -eq 'chat') { $p.Chat.Kill() }
        elseif (-not $p.Proc.HasExited) { & taskkill.exe /T /F /PID $p.Proc.Id 2>&1 | Out-Null }
    }
})

$form.Add_FormClosed({
    if ($script:Clicks) { $script:Clicks.Dispose() }
    if ($script:Keys) { $script:Keys.Dispose() }
})

Restore-WindowPlacement
[void]$form.ShowDialog()

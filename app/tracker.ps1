# Screen Time tracker (Windows). Runs hidden in the background, started at logon.
# Every 5 seconds it records which app/window you're using (and, for Chrome/Brave,
# which page) into activity.tsv. The dashboard (server.py) turns that into reports.

param([switch]$Test)
$ErrorActionPreference = 'Stop'
$Dir      = Split-Path -Parent $MyInvocation.MyCommand.Path
$DataDir  = Join-Path $env:LOCALAPPDATA 'ScreenTime'

if (-not (Test-Path $DataDir)) { New-Item -ItemType Directory $DataDir | Out-Null }

$LogFile  = Join-Path $DataDir 'log.csv'
$TickSec  = 5
$IdleMax  = 600   # seconds without input before focused-but-silent YouTube stops counting

# Only one tracker at a time
$created = $false
$mutex = New-Object System.Threading.Mutex($true, 'Global\YouTubeTimeTracker', [ref]$created)
if (-not $created -and -not $Test) { exit }

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

public static class YtWin {
    delegate bool EnumProc(IntPtr h, IntPtr p);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr p);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [StructLayout(LayoutKind.Sequential)] struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUTINFO i);

    public class Win { public IntPtr Handle; public string Title; public string Proc; public bool Foreground; public uint Pid; }

    public static List<Win> BrowserWindows() {
        var list = new List<Win>();
        IntPtr fg = GetForegroundWindow();
        var names = new Dictionary<uint, string>();
        EnumWindows((h, p) => {
            if (!IsWindowVisible(h)) return true;
            var sb = new StringBuilder(1024);
            if (GetWindowText(h, sb, 1024) == 0) return true;
            uint pid; GetWindowThreadProcessId(h, out pid);
            string name;
            if (!names.TryGetValue(pid, out name)) {
                try { name = Process.GetProcessById((int)pid).ProcessName.ToLowerInvariant(); } catch { name = ""; }
                names[pid] = name;
            }
            if (name == "chrome" || name == "brave")
                list.Add(new Win { Handle = h, Title = sb.ToString(), Proc = name, Foreground = (h == fg) });
            return true;
        }, IntPtr.Zero);
        return list;
    }

    // The window you're using right now, whatever app it belongs to.
    public static Win Foreground() {
        IntPtr h = GetForegroundWindow();
        if (h == IntPtr.Zero) return null;
        var sb = new StringBuilder(1024);
        GetWindowText(h, sb, 1024);
        uint pid; GetWindowThreadProcessId(h, out pid);
        string name = "";
        try { name = Process.GetProcessById((int)pid).ProcessName.ToLowerInvariant(); } catch { }
        return new Win { Handle = h, Title = sb.ToString(), Proc = name, Foreground = true, Pid = pid };
    }

    [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern bool QueryFullProcessImageName(IntPtr h, int flags, StringBuilder s, ref int size);
    public static string ExePath(uint pid) {
        IntPtr h = OpenProcess(0x1000 /*QUERY_LIMITED_INFORMATION*/, false, pid);
        if (h == IntPtr.Zero) return "";
        try { var sb = new StringBuilder(1024); int n = 1024; return QueryFullProcessImageName(h, 0, sb, ref n) ? sb.ToString() : ""; }
        finally { CloseHandle(h); }
    }

    public static double IdleSeconds() {
        var i = new LASTINPUTINFO(); i.cbSize = (uint)Marshal.SizeOf(i);
        GetLastInputInfo(ref i);
        return ((uint)Environment.TickCount - i.dwTime) / 1000.0;
    }
}

[ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] class MMDeviceEnumeratorCom { }

[ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDeviceEnumerator {
    int EnumAudioEndpoints(int dataFlow, int stateMask, out IntPtr devices);
    int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice device);
}
[ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDevice {
    int Activate(ref Guid iid, int clsCtx, IntPtr p, [MarshalAs(UnmanagedType.IUnknown)] out object o);
}
[ComImport, Guid("77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAudioSessionManager2 {
    int GetAudioSessionControl(IntPtr a, int b, out IntPtr c);
    int GetSimpleAudioVolume(IntPtr a, int b, out IntPtr c);
    int GetSessionEnumerator(out IAudioSessionEnumerator e);
}
[ComImport, Guid("E2F5BB11-0570-40CA-ACDD-3AA01277DEE8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAudioSessionEnumerator {
    int GetCount(out int n);
    int GetSession(int i, out IAudioSessionControl2 s);
}
[ComImport, Guid("bfb7ff88-7239-4fc9-8fa2-07c950be9c6d"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAudioSessionControl2 {
    int GetState(out int state);
    int GetDisplayName(out IntPtr s);
    int SetDisplayName(IntPtr s, IntPtr g);
    int GetIconPath(out IntPtr s);
    int SetIconPath(IntPtr s, IntPtr g);
    int GetGroupingParam(out Guid g);
    int SetGroupingParam(IntPtr g, IntPtr c);
    int RegisterAudioSessionNotification(IntPtr n);
    int UnregisterAudioSessionNotification(IntPtr n);
    int GetSessionIdentifier(out IntPtr s);
    int GetSessionInstanceIdentifier(out IntPtr s);
    int GetProcessId(out uint pid);
}
[ComImport, Guid("C02216F6-8C67-4B5B-9D00-D008E73E0064"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAudioMeterInformation { int GetPeakValue(out float peak); }

public static class YtAudio {
    // Returns lowercase process names ("chrome", "brave") that currently have an active audio session.
    public static string[] PlayingProcesses() {
        var result = new List<string>();
        try {
            var en = (IMMDeviceEnumerator)new MMDeviceEnumeratorCom();
            IMMDevice dev;
            if (en.GetDefaultAudioEndpoint(0 /*render*/, 1 /*multimedia*/, out dev) != 0 || dev == null) return result.ToArray();
            Guid iid = typeof(IAudioSessionManager2).GUID;
            object o;
            dev.Activate(ref iid, 23 /*CLSCTX_ALL*/, IntPtr.Zero, out o);
            var mgr = (IAudioSessionManager2)o;
            IAudioSessionEnumerator se;
            mgr.GetSessionEnumerator(out se);
            int n; se.GetCount(out n);
            for (int i = 0; i < n; i++) {
                IAudioSessionControl2 s; se.GetSession(i, out s);
                int state; s.GetState(out state);
                if (state != 1) continue;                    // 1 = active
                float peak = 0;
                try { ((IAudioMeterInformation)s).GetPeakValue(out peak); } catch { peak = 1; }
                uint pid; s.GetProcessId(out pid);
                string name = "";
                try { name = Process.GetProcessById((int)pid).ProcessName.ToLowerInvariant(); } catch { }
                if (name != "" && peak > 0.0001f && !result.Contains(name)) result.Add(name);
            }
        } catch { }
        return result.ToArray();
    }
}
'@


# --- What gets logged -------------------------------------------------------
# Every tick, at most ONE browser window gets credit (so nothing is double counted):
#   1. The focused Chrome/Brave window, if you've used mouse/keyboard in the last
#      10 minutes or that browser is playing sound (watching a video hands-free).
#   2. Otherwise, a media tab (YouTube, Netflix, Spotify...) in a browser that is
#      playing sound, even if minimised or behind other apps ("background").
# Rows go to activity.tsv:  minute <TAB> browser <TAB> seconds <TAB> mode <TAB> window title

$MediaPattern = '(?i)(^|\s-\s)(YouTube( Music)?|Netflix|Spotify|Prime Video|JioCinema|JioHotstar|Hotstar|Twitch|SoundCloud|Disney\+)(\s-\s|$)'
$ActivityFile = Join-Path $DataDir 'activity.tsv'

# Not real "apps": lock screen, task switcher, desktop shell pieces.
$Ignore = @('', 'idle', 'lockapp', 'logonui', 'searchhost', 'searchapp', 'shellexperiencehost', 'startmenuexperiencehost',
            'shellhost', 'textinputhost', 'screenclippinghost', 'consent', 'rundll32')

# Remember every app once: friendly name, exe path, and its icon (for the dashboard).
$AppsFile = Join-Path $DataDir 'apps.tsv'
$IconDir  = Join-Path $DataDir 'icons'
$KnownApps = @{}
if (Test-Path $AppsFile) { Get-Content $AppsFile -Encoding utf8 | ForEach-Object { $KnownApps[($_ -split "`t")[0]] = $true } }
Add-Type -AssemblyName System.Drawing

function Register-App($proc, $procId) {
    if ($KnownApps.ContainsKey($proc)) { return }
    $KnownApps[$proc] = $true
    $path = [YtWin]::ExePath($procId)
    $name = $proc
    try { $d = (Get-Item $path).VersionInfo.FileDescription; if ($d) { $name = $d.Trim() } } catch { }
    Add-Content -Path $AppsFile -Value ("{0}`t{1}`t{2}" -f $proc, $name, $path) -Encoding utf8
    try {
        if (-not (Test-Path $IconDir)) { New-Item -ItemType Directory $IconDir | Out-Null }
        $ico = [System.Drawing.Icon]::ExtractAssociatedIcon($path)
        $ico.ToBitmap().Save((Join-Path $IconDir "$proc.png"), [System.Drawing.Imaging.ImageFormat]::Png)
    } catch { }
}

function Get-Credit {
    $playing = [YtAudio]::PlayingProcesses()
    $idle    = [YtWin]::IdleSeconds()
    $fg      = [YtWin]::Foreground()
    if ($fg -and $Ignore -notcontains $fg.Proc -and ($idle -lt $IdleMax -or $playing -contains $fg.Proc)) {
        Register-App $fg.Proc $fg.Pid
        return [pscustomobject]@{ Proc = $fg.Proc; Title = $fg.Title; Mode = 'active' }
    }
    $wins = [YtWin]::BrowserWindows()
    foreach ($w in $wins) {
        if ($playing -contains $w.Proc -and $w.Title -match $MediaPattern) {
            return [pscustomobject]@{ Proc = $w.Proc; Title = $w.Title; Mode = 'background' }
        }
    }
    return $null
}

if ($Test) {
    [YtWin]::BrowserWindows() | Select-Object Proc, Foreground, Title | Format-Table -AutoSize -Wrap | Out-String | Write-Host
    Write-Host ("Browsers playing audio : " + ([YtAudio]::PlayingProcesses() -join ', '))
    Write-Host ("Idle seconds           : " + [math]::Round([YtWin]::IdleSeconds()))
    $c = Get-Credit
    Write-Host ("Would count right now  : " + $(if ($c) { "$($c.Proc) [$($c.Mode)] $($c.Title)" } else { 'nothing' }))
    exit
}

$bucket = @{}
$bucketMinute = (Get-Date).ToString('yyyy-MM-dd HH:mm')

function Save-Bucket {
    $out = foreach ($k in $script:bucket.Keys) {
        $b = $script:bucket[$k]
        "{0}`t{1}`t{2}`t{3}`t{4}" -f $script:bucketMinute, $b.Proc, [int]$b.Sec, $b.Mode, $b.Title
    }
    if ($out) { Add-Content -Path $ActivityFile -Value $out -Encoding utf8 }
    $script:bucket = @{}
}

while ($true) {
    try {
        $now = (Get-Date).ToString('yyyy-MM-dd HH:mm')
        if ($now -ne $bucketMinute) { Save-Bucket; $bucketMinute = $now }
        $c = Get-Credit
        if ($c) {
            $title = ($c.Title -replace "[`t`r`n]", ' ')
            $key = "$($c.Proc)|$($c.Mode)|$title"
            if (-not $bucket.ContainsKey($key)) { $bucket[$key] = @{ Proc = $c.Proc; Mode = $c.Mode; Title = $title; Sec = 0 } }
            $bucket[$key].Sec += $TickSec
        }
    } catch { }
    Start-Sleep -Seconds $TickSec
}

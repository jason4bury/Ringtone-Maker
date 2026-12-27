<#
.SYNOPSIS
    Ringtone Maker - cuts any part of an MP3 into a phone ringtone or alert sound.

.DESCRIPTION
    Lists the songs in your music folder (or opens any MP3, M4A, FLAC or WAV), draws the song as a
    waveform, lets you drag start and end marks over the part you want, adds a fade in and out and,
    if you like, makes it louder, then saves it as an iPhone ringtone (.m4r) or an Android one (.mp3).
    FFmpeg (free) does the reading and the cutting.

    Project layout (house style):
        <project>\Source\               the git repo (this script is in Source\src\)
        <project>\Source\assets\        icon (.ico) and logo (.png)
        <project>\Builds\               "Ringtone Maker v<version>\" release folders, their zips and
                                        "Ringtone Maker.lnk", made by Build.cmd (no exe)
    Settings and the list of ringtones you've made: %APPDATA%\Ringtone Maker
    The remembered song list: %LOCALAPPDATA%\Ringtone Maker

.NOTES
    Author:    Jason Rhodes
    Copyright: (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
    Version:   see $script:AppVersion below and CHANGELOG.md
    Runs in Windows PowerShell 5.1 on an STA thread (WPF needs it).
#>

#Requires -Version 5.1

$ErrorActionPreference = 'Stop'

# The version lives here and in CHANGELOG.md; Build.cmd stops if they disagree.
# Two-digit minor: 1.00, 1.01 ... 1.10. The release folder is "Ringtone Maker v<version>".
$script:AppName     = 'Ringtone Maker'
$script:AppVersion  = '1.03'
$script:Description = 'PowerShell/WPF tool for cutting any part of an MP3 into a phone ringtone or alert sound'
$script:Copyright   = 'Copyright (c) 2026 Jason Rhodes'
$script:RepoUrl     = 'https://github.com/jason4bury/Ringtone-Maker'
$script:IsPrivate   = $false   # private tools keep their data in <project>\Data
$script:AppId       = 'jason4bury.Ringtone-Maker'   # taskbar ID; the shortcut made by New-RingtoneMakerShortcut.ps1 uses the same one

# The app's one colour, fixed at build time (no colour setting in the app). Change it here only;
# the light and dark shades are worked out from it. tools\Make-Icon.ps1 reads it to draw the icon.
$script:AccentColour = '#00838F'   # Lagoon (chosen at build time; no colour setting in the app)
$script:FillColour   = '#00838F'   # behind white text: 4.6:1, easy to read

# iPhones only offer ringtones up to 40 seconds long.
$script:IphoneMax = 40.0
# The shortest part it cuts, in seconds.
$script:MinLength = 0.5

# ---------------------------------------------------------------------------
#  Where is everything? No exe: this script runs from Source\src\ (while
#  developing) or from a release folder, Builds\Ringtone Maker v<version>\ (or
#  wherever the release zip was unpacked), with assets\ beside it.
# ---------------------------------------------------------------------------
# WPF needs an STA thread. Started any other way, restart in Windows PowerShell with -STA.
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    Start-Process -FilePath $ps -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"")
    return
}

# One taskbar button with the tool's own icon (not PowerShell's), and pinning it pins the tool.
try {
    Add-Type -Namespace 'HomeTool' -Name 'Shell' -MemberDefinition '[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string appId);'
    [void][HomeTool.Shell]::SetCurrentProcessExplicitAppUserModelID($script:AppId)
} catch { Write-Verbose "No taskbar ID: $($_.Exception.Message)" }

$script:ProgramDir = Split-Path -Parent $PSCommandPath
$script:AssetsDir  = @((Join-Path $script:ProgramDir 'assets'), (Join-Path (Split-Path -Parent $script:ProgramDir) 'assets')) |
    Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $script:AssetsDir) { $script:AssetsDir = Join-Path $script:ProgramDir 'assets' }

function Get-DataDir {
    <# Public tools: %APPDATA%\<App Name>. Never inside Source\ (keeps personal data out of git) or a
       release folder (each version has its own). RM_DATA_DIR overrides it (for tests). #>
    if ($env:RM_DATA_DIR) { return $env:RM_DATA_DIR }
    if (-not $script:IsPrivate) { return (Join-Path $env:APPDATA $script:AppName) }
    $up = Split-Path -Parent $script:ProgramDir
    if (@('Source', 'Builds') -contains (Split-Path -Leaf $up)) { return (Join-Path (Split-Path -Parent $up) 'Data') }
    return (Join-Path $script:ProgramDir 'Data')
}
$script:DataDir      = Get-DataDir
$script:LocalDir     = if ($env:RM_DATA_DIR) { Join-Path $env:RM_DATA_DIR 'Local' } else { Join-Path $env:LOCALAPPDATA $script:AppName }
$script:SettingsPath = Join-Path $script:DataDir 'settings.json'
$script:MadePath     = Join-Path $script:DataDir 'ringtones.json'
$script:LogPath      = Join-Path $script:DataDir "$($script:AppName).log"
$script:SongCache    = Join-Path $script:LocalDir 'songs.txt'
foreach ($d in $script:DataDir, $script:LocalDir) {
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml, Microsoft.VisualBasic

# Folder picker: when this tool needs the user to choose a folder, use
#   $dlg = New-Object HomeTools.FolderDialog; $dlg.Description = '...'; if ($dlg.ShowDialog() -eq 'OK') { $dlg.SelectedPath }
# (Windows' own Explorer-style box), never System.Windows.Forms.FolderBrowserDialog.
# ---------------------------------------------------------------------------
#  Home Tools folder picker (shared helper, v1.00)
#
#  Windows' own Explorer-style "Select Folder" box (IFileOpenDialog with
#  FOS_PICKFOLDERS) in place of the old "Browse For Folder" tree.
#
#  HomeTools.FolderDialog has the same members as
#  System.Windows.Forms.FolderBrowserDialog, so a tool swaps
#      New-Object System.Windows.Forms.FolderBrowserDialog
#  for
#      New-Object HomeTools.FolderDialog
#  and keeps the rest of its code (Description, SelectedPath, ShowDialog,
#  Dispose, the "-eq 'OK'" checks).
#
#  - Description becomes the box's title; SelectedPath is where it opens
#    (or the nearest folder above it that still exists).
#  - ShowDialog() / ShowDialog($owner): $owner can be a WinForms form, a WPF
#    window, a window handle or nothing (then the active window owns it).
#  - Returns [System.Windows.Forms.DialogResult] OK / Cancel when WinForms is
#    loaded, or the text 'OK' / 'Cancel' when it isn't (compares the same).
#  - No generic collections, so it compiles in Windows PowerShell 5.1 and
#    PowerShell 7 alike.
#
#  Canonical copy: E:\Created\_shared\Folder-Picker\Folder-Picker.ps1.
#  Tools are single-file builds, so each tool carries its own copy of this block.
# ---------------------------------------------------------------------------
if (-not ('HomeTools.FolderDialog' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
namespace HomeTools {
    [ComImport, Guid("DC1C5A9C-E88A-4dde-A5A1-60F82A20AEF7")] internal class FileOpenDialogCom { }
    [ComImport, Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IShellItem {
        void BindToHandler(IntPtr pbc, ref Guid bhid, ref Guid riid, out IntPtr ppv);
        void GetParent(out IShellItem ppsi);
        void GetDisplayName(uint sigdnName, [MarshalAs(UnmanagedType.LPWStr)] out string ppszName);
        void GetAttributes(uint sfgaoMask, out uint psfgaoAttribs);
        void Compare(IShellItem psi, uint hint, out int piOrder);
    }
    [ComImport, Guid("42f85136-db7e-439c-85f1-e4075d135fc8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IFileOpenDialog {
        [PreserveSig] int Show(IntPtr parent);
        void SetFileTypes(uint cFileTypes, IntPtr rgFilterSpec);
        void SetFileTypeIndex(uint iFileType);
        void GetFileTypeIndex(out uint piFileType);
        void Advise(IntPtr pfde, out uint pdwCookie);
        void Unadvise(uint dwCookie);
        void SetOptions(uint fos);
        void GetOptions(out uint pfos);
        void SetDefaultFolder(IShellItem psi);
        void SetFolder(IShellItem psi);
        void GetFolder(out IShellItem ppsi);
        void GetCurrentSelection(out IShellItem ppsi);
        void SetFileName([MarshalAs(UnmanagedType.LPWStr)] string pszName);
        void GetFileName([MarshalAs(UnmanagedType.LPWStr)] out string pszName);
        void SetTitle([MarshalAs(UnmanagedType.LPWStr)] string pszTitle);
        void SetOkButtonLabel([MarshalAs(UnmanagedType.LPWStr)] string pszText);
        void SetFileNameLabel([MarshalAs(UnmanagedType.LPWStr)] string pszLabel);
        void GetResult(out IShellItem ppsi);
    }
    public class FolderDialog : IDisposable {
        [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
        private static extern void SHCreateItemFromParsingName(string pszPath, IntPtr pbc, ref Guid riid, out IShellItem ppv);
        [DllImport("user32.dll")] private static extern IntPtr GetActiveWindow();

        public string Description = "";
        public string SelectedPath = "";
        public string InitialDirectory = "";
        public string OkButtonLabel = "";
        public bool ShowNewFolderButton = true;      // kept for FolderBrowserDialog code; the new box always has New folder
        public bool UseDescriptionForTitle = true;
        public bool AutoUpgradeEnabled = true;      // kept for FolderBrowserDialog code; always the new box
        public object RootFolder;                    // kept for FolderBrowserDialog code; not used
        public object Tag;

        public object ShowDialog() { return ShowDialog(null); }

        public object ShowDialog(object owner) {
            IFileOpenDialog dlg = (IFileOpenDialog)new FileOpenDialogCom();
            try {
                uint options;
                dlg.GetOptions(out options);
                dlg.SetOptions(options | 0x20 | 0x40 | 0x800);   // pick folders, file system only, must exist
                if (!string.IsNullOrEmpty(Description)) { dlg.SetTitle(Description.Replace("\r", " ").Replace("\n", " ")); }
                if (!string.IsNullOrEmpty(OkButtonLabel)) { dlg.SetOkButtonLabel(OkButtonLabel); }
                string start = NearestFolder(string.IsNullOrEmpty(SelectedPath) ? InitialDirectory : SelectedPath);
                if (start != null) {
                    try { Guid g = typeof(IShellItem).GUID; IShellItem item; SHCreateItemFromParsingName(start, IntPtr.Zero, ref g, out item); dlg.SetFolder(item); }
                    catch (Exception) { }
                }
                if (dlg.Show(OwnerHandle(owner)) != 0) { return Result("Cancel"); }
                IShellItem result;
                dlg.GetResult(out result);
                string path;
                result.GetDisplayName(0x80058000, out path);   // SIGDN_FILESYSPATH
                SelectedPath = path;
                return Result("OK");
            } finally { Marshal.ReleaseComObject(dlg); }
        }

        public void Reset() { Description = ""; SelectedPath = ""; InitialDirectory = ""; OkButtonLabel = ""; }
        public void Dispose() { }

        private static string NearestFolder(string path) {
            try {
                string p = string.IsNullOrEmpty(path) ? null : path.Trim().Trim('"');
                while (!string.IsNullOrEmpty(p)) {
                    if (Directory.Exists(p)) { return p; }
                    p = Path.GetDirectoryName(p);
                }
            } catch (Exception) { }
            return null;
        }

        private static IntPtr OwnerHandle(object owner) {
            try {
                if (owner is IntPtr) { return (IntPtr)owner; }
                if (owner != null) {
                    PropertyInfo h = owner.GetType().GetProperty("Handle");
                    if (h != null && h.PropertyType == typeof(IntPtr)) { return (IntPtr)h.GetValue(owner, null); }
                    Type helper = FindType("System.Windows.Interop.WindowInteropHelper");   // WPF window
                    if (helper != null) {
                        object w = Activator.CreateInstance(helper, new object[] { owner });
                        return (IntPtr)helper.GetProperty("Handle").GetValue(w, null);
                    }
                }
            } catch (Exception) { }
            return GetActiveWindow();
        }

        private static object Result(string name) {
            Type t = FindType("System.Windows.Forms.DialogResult");
            if (t != null) { return Enum.Parse(t, name); }
            return name;
        }

        private static Type FindType(string fullName) {
            foreach (Assembly a in AppDomain.CurrentDomain.GetAssemblies()) {
                Type t = a.GetType(fullName, false);
                if (t != null) { return t; }
            }
            return null;
        }
    }
}
'@
}



# ---------------------------------------------------------------------------
#  The parts that need to be quick: finding songs, reading a song's sound
#  for the waveform (FFmpeg in the background), drawing it, and running
#  FFmpeg to make a ringtone. Each job runs on its own thread and sets Done
#  when it's finished; the window's timer looks at them.
# ---------------------------------------------------------------------------
if (-not ('RingtoneMaker.PeakJob' -as [type])) {
    $refs = @([Windows.Media.Geometry].Assembly.Location, [Windows.DependencyObject].Assembly.Location, [System.Xaml.XamlReader].Assembly.Location)
    Add-Type -ReferencedAssemblies $refs -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows;
using System.Windows.Media;
namespace RingtoneMaker {
    public class Bindable : INotifyPropertyChanged {
        public event PropertyChangedEventHandler PropertyChanged;
        protected void Changed(string name) { PropertyChangedEventHandler h = PropertyChanged; if (h != null) h(this, new PropertyChangedEventArgs(name)); }
    }

    public class SongRow {
        public string Path { get; set; }
        public string Name { get; set; }
        public string Folder { get; set; }
        public string Key;
    }

    public class MadeRow : Bindable {
        public object Data { get; set; }
        public string Path { get; set; }
        private string name = ""; public string Name { get { return name; } set { name = value; Changed("Name"); } }
        private string info = ""; public string Info { get { return info; } set { info = value; Changed("Info"); } }
        private string kind = ""; public string Kind { get { return kind; } set { kind = value; Changed("Kind"); } }
        private bool missing; public bool Missing { get { return missing; } set { missing = value; Changed("Missing"); Changed("MissingVisibility"); Changed("NameOpacity"); } }
        public string MissingVisibility { get { return missing ? "Visible" : "Collapsed"; } }
        public double NameOpacity { get { return missing ? 0.55 : 1.0; } }
        private bool playing; public bool Playing { get { return playing; } set { playing = value; Changed("Playing"); Changed("PlayGlyph"); Changed("PlayTip"); } }
        public string PlayGlyph { get { return playing ? "\uE71A" : "\uE768"; } }
        public string PlayTip { get { return playing ? "Stop" : "Play it"; } }
    }

    public static class Library {
        static readonly string[] Ext = { ".mp3", ".m4a", ".flac", ".wav" };
        public static bool IsAudio(string path) {
            string e = System.IO.Path.GetExtension(path);
            foreach (string x in Ext) { if (string.Equals(e, x, StringComparison.OrdinalIgnoreCase)) return true; }
            return false;
        }
        public static List<string> Scan(string root) {
            List<string> list = new List<string>();
            Stack<string> todo = new Stack<string>();
            todo.Push(root);
            while (todo.Count > 0) {
                string d = todo.Pop();
                try { foreach (string f in Directory.GetFiles(d)) { if (IsAudio(f)) list.Add(f); } } catch (Exception) { /* a folder that can't be read is skipped */ }
                try {
                    foreach (string s in Directory.GetDirectories(d)) {
                        try {
                            FileAttributes a = File.GetAttributes(s);
                            if ((a & FileAttributes.System) != 0 && (a & FileAttributes.Hidden) != 0) continue;   // such as $RECYCLE.BIN
                            if ((a & FileAttributes.ReparsePoint) != 0) continue;                                 // links that could loop
                        } catch (Exception) { continue; }
                        todo.Push(s);
                    }
                } catch (Exception) { /* a folder that can't be listed is skipped */ }
            }
            list.Sort(StringComparer.OrdinalIgnoreCase);
            return list;
        }
        public static List<SongRow> Rows(IList<string> paths, string root) {
            List<SongRow> rows = new List<SongRow>(paths.Count);
            string r = string.IsNullOrEmpty(root) ? "" : root.TrimEnd('\\') + "\\";
            foreach (string p in paths) {
                SongRow row = new SongRow();
                row.Path = p;
                row.Name = System.IO.Path.GetFileNameWithoutExtension(p);
                string dir = System.IO.Path.GetDirectoryName(p) ?? "";
                if (r.Length > 0 && (dir + "\\").StartsWith(r, StringComparison.OrdinalIgnoreCase)) dir = (dir + "\\").Substring(r.Length).TrimEnd('\\');
                row.Folder = dir;
                row.Key = (row.Name + " " + dir).ToLowerInvariant();
                rows.Add(row);
            }
            return rows;
        }
        public static List<SongRow> Filter(List<SongRow> all, string query) {
            string[] words = (query ?? "").ToLowerInvariant().Split(new char[] { ' ', '\t' }, StringSplitOptions.RemoveEmptyEntries);
            if (words.Length == 0) return all;
            List<SongRow> hits = new List<SongRow>();
            foreach (SongRow s in all) {
                bool ok = true;
                foreach (string w in words) { if (s.Key.IndexOf(w, StringComparison.Ordinal) < 0) { ok = false; break; } }
                if (ok) hits.Add(s);
            }
            return hits;
        }
    }

    public class ScanJob {
        public volatile bool Done;
        public List<string> Paths;
        public string Error;
        public string Root;
        public void Start(string root) {
            Root = root;
            Thread t = new Thread(delegate () {
                try { Paths = Library.Scan(root); } catch (Exception e) { Error = e.Message; }
                Done = true;
            });
            t.IsBackground = true;
            t.Start();
        }
    }

    // Reads a song through FFmpeg as low-rate mono sound and keeps how loud each hundredth of a second is.
    public class PeakJob {
        public const int Rate = 8000;
        public const int PerSecond = 100;
        public volatile bool Done;
        public string Error;
        public float[] Peaks;
        public double Seconds;
        public string Title = "", Artist = "", Album = "";
        public string File;
        private Process proc;
        private volatile bool cancelled;

        public void Start(string ffmpeg, string file) {
            File = file;
            Thread t = new Thread(delegate () {
                try { Run(ffmpeg); } catch (Exception e) { if (!cancelled) Error = e.Message; }
                Done = true;
            });
            t.IsBackground = true;
            t.Start();
        }

        public void Cancel() {
            cancelled = true;
            try { if (proc != null && !proc.HasExited) proc.Kill(); } catch (Exception) { /* best effort: it may have ended already */ }
        }

        private void Run(string ffmpeg) {
            ProcessStartInfo psi = new ProcessStartInfo(ffmpeg,
                "-hide_banner -nostdin -i \"" + File + "\" -map 0:a:0 -vn -ac 1 -ar " + Rate + " -f s16le -acodec pcm_s16le pipe:1");
            psi.UseShellExecute = false; psi.CreateNoWindow = true;
            psi.RedirectStandardOutput = true; psi.RedirectStandardError = true;
            psi.StandardErrorEncoding = Encoding.UTF8;
            StringBuilder err = new StringBuilder();
            proc = new Process();
            proc.StartInfo = psi;
            proc.ErrorDataReceived += delegate (object s, DataReceivedEventArgs e) { if (e.Data != null) { lock (err) { err.AppendLine(e.Data); } } };
            proc.Start();
            proc.BeginErrorReadLine();
            List<float> peaks = new List<float>(60000);
            int per = Rate / PerSecond, count = 0;
            double sum = 0;
            long samples = 0;
            byte[] buf = new byte[65536];
            int carry = -1;
            Stream o = proc.StandardOutput.BaseStream;
            int n;
            while ((n = o.Read(buf, 0, buf.Length)) > 0) {
                int i = 0;
                if (carry >= 0) {
                    short v0 = (short)(carry | (buf[0] << 8));
                    sum += (double)v0 * v0; samples++;
                    if (++count == per) { peaks.Add((float)Math.Sqrt(sum / count)); sum = 0; count = 0; }
                    i = 1; carry = -1;
                }
                for (; i + 1 < n; i += 2) {
                    short v = (short)(buf[i] | (buf[i + 1] << 8));
                    sum += (double)v * v; samples++;
                    if (++count == per) { peaks.Add((float)Math.Sqrt(sum / count)); sum = 0; count = 0; }
                }
                if (i < n) carry = buf[i];
                if (cancelled) break;
            }
            if (count > 0) peaks.Add((float)Math.Sqrt(sum / count));
            proc.WaitForExit();
            if (cancelled) return;
            string text;
            lock (err) { text = err.ToString(); }
            ReadTags(text);
            Seconds = samples / (double)Rate;
            float top = 0;
            foreach (float p in peaks) { if (p > top) top = p; }
            if (top > 0.5f) { for (int k = 0; k < peaks.Count; k++) peaks[k] = peaks[k] / top; }
            Peaks = peaks.ToArray();
            if (samples == 0) {
                string[] lines = text.Trim().Split('\n');
                Error = lines.Length > 0 ? lines[lines.Length - 1].Trim() : "FFmpeg found no sound in it.";
            }
        }

        private void ReadTags(string text) {
            bool inMeta = false;
            foreach (string raw in text.Split('\n')) {
                string line = raw.TrimEnd('\r');
                if (line == "  Metadata:") { inMeta = true; continue; }
                if (line.StartsWith("  Duration") || line.StartsWith("Output #") || line.StartsWith("  Stream #")) { if (inMeta) break; continue; }
                if (!inMeta) continue;
                Match m = Regex.Match(line, @"^    (\S+)\s*: (.*)$");
                if (!m.Success) continue;
                string key = m.Groups[1].Value.ToLowerInvariant(), val = m.Groups[2].Value.Trim();
                if (key == "title" && Title.Length == 0) Title = val;
                else if (key == "artist" && Artist.Length == 0) Artist = val;
                else if (key == "album_artist" && Artist.Length == 0) Artist = val;
                else if (key == "album" && Album.Length == 0) Album = val;
            }
        }
    }

    // Runs FFmpeg (or anything) in the background and keeps the end of what it said.
    public class ProcJob {
        public volatile bool Done;
        public int ExitCode = -1;
        public string Error = "";
        public object Tag;
        public void Start(string exe, string args) {
            Thread t = new Thread(delegate () {
                try {
                    ProcessStartInfo psi = new ProcessStartInfo(exe, args);
                    psi.UseShellExecute = false; psi.CreateNoWindow = true;
                    psi.RedirectStandardError = true; psi.StandardErrorEncoding = Encoding.UTF8;
                    using (Process p = Process.Start(psi)) {
                        string err = p.StandardError.ReadToEnd();
                        p.WaitForExit();
                        ExitCode = p.ExitCode;
                        string[] lines = err.Trim().Split('\n');
                        int from = Math.Max(0, lines.Length - 6);
                        Error = string.Join("\n", lines, from, lines.Length - from).Trim();
                    }
                } catch (Exception e) { Error = e.Message; ExitCode = -1; }
                Done = true;
            });
            t.IsBackground = true;
            t.Start();
        }
    }

    // Is there a program set to open this kind of file (such as .m4r)?
    public static class Assoc {
        [System.Runtime.InteropServices.DllImport("shlwapi.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
        static extern uint AssocQueryString(uint flags, uint str, string assoc, string extra, StringBuilder outStr, ref uint outLen);
        public static string Program(string ext) {
            uint len = 1024; StringBuilder sb = new StringBuilder(1024);
            uint hr = AssocQueryString(0x400, 2, ext, null, sb, ref len);   // ASSOCF_INIT_IGNOREUNKNOWN, ASSOCSTR_EXECUTABLE
            if (hr != 0) return null;
            string exe = sb.ToString();
            if (exe.Length == 0 || exe.EndsWith("OpenWith.exe", StringComparison.OrdinalIgnoreCase)) return null;
            return exe;
        }
    }

    // The waveform: one column per pixel, mirrored round the middle. With from/to it draws only that
    // part, shaped by the fade in and out so you see what you'll hear.
    public static class Wave {
        public static Geometry Build(float[] peaks, double seconds, double width, double height, double from, double to, double fadeIn, double fadeOut) {
            StreamGeometry g = new StreamGeometry();
            if (peaks == null || peaks.Length == 0 || width < 2 || height < 4 || seconds <= 0) { g.Freeze(); return g; }
            int cols = (int)Math.Floor(width);
            int x0 = Math.Max(0, (int)Math.Floor(from / seconds * width));
            int x1 = Math.Min(cols - 1, (int)Math.Ceiling(to / seconds * width) - 1);
            if (x1 < x0) { g.Freeze(); return g; }
            double mid = height / 2, amp = height / 2 - 3;
            double[] h = new double[x1 - x0 + 1];
            for (int x = x0; x <= x1; x++) {
                int a = (int)((double)x / width * peaks.Length);
                int b = (int)((double)(x + 1) / width * peaks.Length);
                if (a >= peaks.Length) a = peaks.Length - 1;
                if (b <= a) b = a + 1;
                if (b > peaks.Length) b = peaks.Length;
                float m = 0;
                for (int i = a; i < b; i++) { if (peaks[i] > m) m = peaks[i]; }
                double t = (x + 0.5) / width * seconds, env = 1;
                if (fadeIn > 0 && t < from + fadeIn) env = Math.Max(0, (t - from) / fadeIn);
                if (fadeOut > 0 && t > to - fadeOut) env = Math.Min(env, Math.Max(0, (to - t) / fadeOut));
                h[x - x0] = Math.Max(0.75, m * amp * env);
            }
            List<Point> pts = new List<Point>(h.Length * 2);
            for (int x = x0; x <= x1; x++) pts.Add(new Point(x + 0.5, mid - h[x - x0]));
            for (int x = x1; x >= x0; x--) pts.Add(new Point(x + 0.5, mid + h[x - x0]));
            using (StreamGeometryContext c = g.Open()) {
                c.BeginFigure(new Point(x0, mid), true, true);
                c.PolyLineTo(pts, false, false);
            }
            g.Freeze();
            return g;
        }
    }
}
'@
}

# ---------------------------------------------------------------------------
#  Small helpers
# ---------------------------------------------------------------------------
$script:Inv = [Globalization.CultureInfo]::InvariantCulture
$script:Dot = [string][char]0x00B7

function Write-AppLog {
    param([string]$Message)
    try { Add-Content -LiteralPath $script:LogPath -Value ('{0}  {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Message) -Encoding UTF8 }
    catch { Write-Verbose "Couldn't write the log: $($_.Exception.Message)" }
}

function Get-AssetImage {
    <# A frozen image for a WPF Image or window Icon, or $null if the asset is missing. #>
    param([string]$Name)
    $path = Join-Path $script:AssetsDir $Name
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    if ($Name -like '*.ico') { return [Windows.Media.Imaging.BitmapFrame]::Create((New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))), 'None', 'OnLoad') }   # every size of the .ico, so the taskbar and title bar get a sharp, full-size icon
    $img = New-Object Windows.Media.Imaging.BitmapImage
    $img.BeginInit()
    $img.StreamSource = New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))
    $img.CacheOption = 'OnLoad'
    $img.EndInit(); $img.Freeze()
    return $img
}

function Get-DefaultOutputFolder {
    <# Where ringtones go unless Settings says otherwise: the Ringtones folder in your Documents. #>
    $docs = [Environment]::GetFolderPath('MyDocuments')
    if (-not $docs) { $docs = Join-Path $env:USERPROFILE 'Documents' }
    return (Join-Path $docs 'Ringtones')
}

function Get-AppSetting {
    <# Settings from settings.json in the data folder, with the defaults for anything unset. #>
    $s = [ordered]@{
        Look         = 'System'    # Light, Dark or System (the same as Windows)
        MusicFolder  = ''          # where the song list comes from; empty until you pick one
        OutputFolder = ''          # where ringtones are saved; empty = Documents\Ringtones
        Kind         = 'iPhone'    # iPhone (.m4r) or Android (.mp3)
        FadeIn       = 0.0
        FadeOut      = 1.5
        Louder       = $false
        LastSong     = ''
        Window       = ''          # where the window was last: left,top,width,height,maximised
        SizeVersion  = 0           # 2 once the bigger window (1620 x 1080) has been used
    }
    if (Test-Path -LiteralPath $script:SettingsPath) {
        try {
            $j = Get-Content -LiteralPath $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in $j.PSObject.Properties) {
                if (-not $s.Contains($p.Name)) { continue }
                switch ($p.Name) {
                    { $_ -in 'FadeIn', 'FadeOut' } { try { $s[$p.Name] = [double]$p.Value } catch { Write-Verbose 'bad number' } }
                    'Louder' { $s[$p.Name] = [bool]$p.Value }
                    'SizeVersion' { try { $s[$p.Name] = [int]$p.Value } catch { Write-Verbose 'bad number' } }
                    default { $s[$p.Name] = [string]$p.Value }
                }
            }
        } catch { Write-AppLog "settings.json couldn't be read: $($_.Exception.Message)" }
    }
    foreach ($k in 'FadeIn', 'FadeOut') { if ($s[$k] -lt 0 -or $s[$k] -gt 10) { $s[$k] = 0.0 } }
    if ($s.Kind -notin 'iPhone', 'Android') { $s.Kind = 'iPhone' }
    return $s
}

function Save-AppSetting {
    try {
        ConvertTo-Json -InputObject ([pscustomobject]$script:Settings) -Depth 3 | Set-Content -LiteralPath $script:SettingsPath -Encoding UTF8
    } catch { Write-AppLog "settings.json couldn't be saved: $($_.Exception.Message)" }
}

function Get-OutputFolder {
    $f = [string]$script:Settings.OutputFolder
    if ($f.Trim()) { return [Environment]::ExpandEnvironmentVariables($f.Trim()) }
    return (Get-DefaultOutputFolder)
}

function Get-MusicFolder {
    $f = [string]$script:Settings.MusicFolder
    if ($f.Trim()) { return [Environment]::ExpandEnvironmentVariables($f.Trim()) }
    return ''
}

function Format-Time([double]$Seconds) {
    <# 1:23.4 (minutes, seconds and tenths) #>
    if ($Seconds -lt 0 -or [double]::IsNaN($Seconds)) { $Seconds = 0 }
    $tenths = [long][Math]::Round($Seconds * 10)
    $m = [Math]::Floor($tenths / 600)
    $s = ($tenths - $m * 600) / 10
    return ('{0}:{1}' -f $m, $s.ToString('00.0', $script:Inv))
}

function Format-Clock([double]$Seconds) {
    <# 3:05 (no tenths) #>
    if ($Seconds -lt 0 -or [double]::IsNaN($Seconds)) { $Seconds = 0 }
    $t = [TimeSpan]::FromSeconds([Math]::Floor($Seconds))
    if ($t.TotalHours -ge 1) { return ('{0}:{1:00}:{2:00}' -f [int][Math]::Floor($t.TotalHours), $t.Minutes, $t.Seconds) }
    return ('{0}:{1:00}' -f $t.Minutes, $t.Seconds)
}

function ConvertFrom-TimeText([string]$Text) {
    <# "83.4", "1:23.4", "1:23" or "1.23,4"-free text to seconds; $null if it isn't a time. #>
    $t = ([string]$Text).Trim().Replace(',', '.')
    if (-not $t) { return $null }
    $parts = $t -split ':'
    if ($parts.Count -gt 3) { return $null }
    $total = 0.0
    foreach ($p in $parts) {
        $v = 0.0
        if (-not [double]::TryParse($p, [Globalization.NumberStyles]::Float, $script:Inv, [ref]$v) -or $v -lt 0) { return $null }
        $total = $total * 60 + $v
    }
    return $total
}

function Get-SafeName([string]$Name, [int]$MaxLength = 100) {
    <# A file name Windows accepts: no \ / : * ? " < > | and no trailing dots or spaces. #>
    $bad = [IO.Path]::GetInvalidFileNameChars()
    $sb = New-Object Text.StringBuilder
    foreach ($ch in ([string]$Name).ToCharArray()) { if ($bad -notcontains $ch) { [void]$sb.Append($ch) } }
    $n = ($sb.ToString() -replace '\s+', ' ').Trim().TrimEnd('.').Trim()
    if ($n.Length -gt $MaxLength) { $n = $n.Substring(0, $MaxLength).Trim() }
    if (-not $n) { $n = 'Ringtone' }
    return $n
}

function Get-CleanTitle([string]$FileName) {
    <# A song's title from its file name: "03 - Song.mp3" and "03. Song.mp3" become "Song". #>
    $n = [IO.Path]::GetFileNameWithoutExtension($FileName)
    $n = $n -replace '^\s*\d{1,3}\s*[-._)]\s*', '' -replace '^\s*\d{1,3}\s+(?=\D)', ''
    if (-not $n.Trim()) { $n = [IO.Path]::GetFileNameWithoutExtension($FileName) }
    return $n.Trim()
}

function Get-FileUri([string]$Path) {
    return (New-Object Uri ([IO.Path]::GetFullPath($Path)))
}

# ---------------------------------------------------------------------------
#  Finding FFmpeg: on the PATH, else where winget, scoop or Chocolatey put it.
# ---------------------------------------------------------------------------
function Find-FFmpeg {
    $c = Get-Command ffmpeg.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($c) { return $c.Source }
    foreach ($p in @("$env:LOCALAPPDATA\Microsoft\WinGet\Links\ffmpeg.exe", "$env:ProgramFiles\ffmpeg\bin\ffmpeg.exe", "$env:USERPROFILE\scoop\shims\ffmpeg.exe", "$env:ProgramData\chocolatey\bin\ffmpeg.exe")) {
        if (Test-Path -LiteralPath $p) { return $p }
    }
    $wg = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'
    if (Test-Path -LiteralPath $wg) {
        $hit = Get-ChildItem -LiteralPath $wg -Directory -Filter '*FFmpeg*' -ErrorAction SilentlyContinue | ForEach-Object { Get-ChildItem -LiteralPath $_.FullName -Filter 'ffmpeg.exe' -Recurse -ErrorAction SilentlyContinue } | Select-Object -First 1
        if ($hit) { return $hit.FullName }
    }
    return $null
}
$script:FFmpeg = if ($env:RM_NO_FFMPEG) { $null } else { Find-FFmpeg }   # RM_NO_FFMPEG: tests only, to see the "FFmpeg is needed" look

# ---------------------------------------------------------------------------
#  Look: Light, Dark or System (follow Windows, the default), used from the next start.
#  The colour is $script:AccentColour at the top; there is no colour setting.
# ---------------------------------------------------------------------------
$script:Settings = Get-AppSetting
$script:StartLook = $script:Settings.Look
function Test-DarkLook {
    switch ($script:Settings.Look) {
        'Dark' { return $true }
        'Light' { return $false }
        default {
            try { return ([int](Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0) }
            catch { return $false }  # no theme setting in the registry: use the light look
        }
    }
}
$script:Dark = Test-DarkLook
if ($env:RM_LOOK -eq 'Dark') { $script:Dark = $true } elseif ($env:RM_LOOK -eq 'Light') { $script:Dark = $false }   # only for screenshots
function Get-Mix([string]$A, [string]$B, [double]$Part) {
    <# Colour A mixed with colour B: Part 0 is all B, 1 is all A. #>
    $ca = [Windows.Media.ColorConverter]::ConvertFromString($A); $cb = [Windows.Media.ColorConverter]::ConvertFromString($B)
    $m = { param($x, $y) [byte][Math]::Round($x * $Part + $y * (1 - $Part)) }
    return '#{0:X2}{1:X2}{2:X2}' -f (& $m $ca.R $cb.R), (& $m $ca.G $cb.G), (& $m $ca.B $cb.B)
}
$tint = if ($script:Dark) {
    @{ Accent = (Get-Mix $script:AccentColour '#FFFFFF' 0.55); Select = (Get-Mix $script:AccentColour '#101618' 0.42); Hover = (Get-Mix $script:AccentColour '#101618' 0.2); Band = (Get-Mix $script:AccentColour '#101618' 0.22) }
} else {
    @{ Accent = $script:FillColour; Select = (Get-Mix $script:AccentColour '#FFFFFF' 0.18); Hover = (Get-Mix $script:AccentColour '#FFFFFF' 0.08); Band = (Get-Mix $script:AccentColour '#FFFFFF' 0.14) }
}
$script:Palette = if ($script:Dark) {
    @{ Page = '#101618'; Card = '#182023'; Line = '#2A3538'; ScrollThumb = '#2A3538'; Ink = '#E3EDEF'; Soft = '#94A7AB'; AccentInk = '#FFFFFF'
       Field = '#0D1214'; Good = '#5CC79A'; Warn = '#E8A93E'; Bad = '#F07178'; Shade = '#0A0E0F'; WaveOut = '#4A5A5E' }
} else {
    @{ Page = '#F0F5F6'; Card = '#FFFFFF'; Line = '#D2DFE1'; ScrollThumb = '#798B8E'; Ink = '#142225'; Soft = '#53676B'; AccentInk = '#FFFFFF'
       Field = '#FFFFFF'; Good = '#1F7A4D'; Warn = '#9A5B00'; Bad = '#B3261E'; Shade = '#E0EBED'; WaveOut = '#B5C4C7' }
}
foreach ($k in $tint.Keys) { $script:Palette[$k] = $tint[$k] }
$script:Palette['Fill'] = $script:FillColour   # buttons, ticks and marks: white text on it stays readable in both looks
$script:BrushConv = New-Object Windows.Media.BrushConverter
function Get-Brush([string]$Key) { return $script:BrushConv.ConvertFromString($script:Palette[$Key]) }

function Set-TitleBar([Windows.Window]$Window) {
    <# A dark title bar in the dark look (Windows 10 20H1 and later; older Windows ignores it). #>
    if (-not $script:Dark) { return }
    try {
        if (-not ('RmDwm' -as [type])) { Add-Type -Namespace '' -Name 'RmDwm' -MemberDefinition '[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr h, int a, ref int v, int s);' }
        $h = (New-Object Windows.Interop.WindowInteropHelper $Window).EnsureHandle()
        $on = 1; [void][RmDwm]::DwmSetWindowAttribute($h, 20, [ref]$on, 4)
    } catch { Write-Verbose 'no dark title bar' }
}

function Expand-Xaml([string]$Xaml) {
    <# Puts the look's colours into a window's XAML ({Page}, {Ink} ...) and the shared styles in place of STYLES. #>
    $Xaml = $Xaml.Replace('STYLES', $script:Styles)
    foreach ($k in $script:Palette.Keys) { $Xaml = $Xaml.Replace("{$k}", $script:Palette[$k]) }
    return $Xaml
}

function New-XamlWindow {
    param([Parameter(Mandatory)][string]$Xaml, [Windows.Window]$Owner)
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml](Expand-Xaml $Xaml))))
    if ($Owner) { $w.Owner = $Owner; $w.Icon = $Owner.Icon }
    elseif ($script:AppIcon) { $w.Icon = $script:AppIcon }
    $w.Add_SourceInitialized({ Set-TitleBar $this })
    return $w
}
$script:AppIcon = Get-AssetImage 'Ringtone-Maker.ico'


# Shared styles: rounded buttons (normal, accent and round), slim scroll bars (as the Home Launcher's),
# text boxes, tick boxes, round choice buttons, drop-down lists, list rows, menus, sliders and progress bars.
$script:Styles = @'
    <Style TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="Padding" Value="14,6"/><Setter Property="Margin" Value="0,0,8,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Background" Value="{Select}"/><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Accent" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="{Fill}"/><Setter Property="Foreground" Value="{AccentInk}"/><Setter Property="BorderBrush" Value="{Fill}"/><Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderThickness="0" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Opacity" Value="0.88"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Opacity" Value="0.7"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.45"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Small" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Padding" Value="10,4"/><Setter Property="Margin" Value="0,0,6,0"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="SmallAccent" TargetType="Button" BasedOn="{StaticResource Accent}">
      <Setter Property="Padding" Value="10,4"/><Setter Property="Margin" Value="0,0,6,0"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="Round" TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Width" Value="40"/><Setter Property="Height" Value="40"/>
      <Setter Property="FontFamily" Value="Segoe MDL2 Assets"/><Setter Property="FontSize" Value="15"/><Setter Property="Margin" Value="3,0"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="Transparent" CornerRadius="20" RenderTransformOrigin="0.5,0.5"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Background" Value="{Select}"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.92" ScaleY="0.92"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.4"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="BigRound" TargetType="Button" BasedOn="{StaticResource Round}">
      <Setter Property="Width" Value="52"/><Setter Property="Height" Value="52"/><Setter Property="FontSize" Value="20"/><Setter Property="Foreground" Value="{AccentInk}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{Fill}" CornerRadius="26" RenderTransformOrigin="0.5,0.5"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Opacity" Value="0.88"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Opacity" Value="0.7"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.94" ScaleY="0.94"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.4"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="BuThumb" TargetType="Thumb">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Thumb">
        <Border x:Name="T" CornerRadius="4" Background="{ScrollThumb}"/>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="T" Property="Background" Value="{Soft}"/></Trigger>
          <Trigger Property="IsDragging" Value="True"><Setter TargetName="T" Property="Background" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="BuPage" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/><Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ScrollBar">
      <Setter Property="Background" Value="Transparent"/>
      <Style.Triggers>
        <Trigger Property="Orientation" Value="Vertical">
          <Setter Property="Width" Value="12"/><Setter Property="MinWidth" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" IsDirectionReversed="True" Width="6" HorizontalAlignment="Center" Margin="0,3">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageUpCommand"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb Style="{StaticResource BuThumb}"/></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageDownCommand"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid>
            <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="PART_Track" Property="Width" Value="9"/></Trigger></ControlTemplate.Triggers>
          </ControlTemplate></Setter.Value></Setter>
        </Trigger>
        <Trigger Property="Orientation" Value="Horizontal">
          <Setter Property="Height" Value="12"/><Setter Property="MinHeight" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" Height="6" VerticalAlignment="Center" Margin="3,0">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageLeftCommand"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb Style="{StaticResource BuThumb}"/></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageRightCommand"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid>
            <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="PART_Track" Property="Height" Value="9"/></Trigger></ControlTemplate.Triggers>
          </ControlTemplate></Setter.Value></Setter>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style x:Key="SlFill" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/><Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RepeatButton"><Border Height="4" CornerRadius="2" Background="{Accent}"/></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="SlThumb" TargetType="Thumb">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Thumb">
        <Ellipse x:Name="E" Width="14" Height="14" Fill="{Accent}" Stroke="{Card}" StrokeThickness="2"/>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="E" Property="Width" Value="16"/><Setter TargetName="E" Property="Height" Value="16"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="Slider">
      <Setter Property="Cursor" Value="Hand"/><Setter Property="IsMoveToPointEnabled" Value="True"/><Setter Property="Focusable" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Slider">
        <Grid Height="20" Background="Transparent">
          <Border Height="4" CornerRadius="2" Background="{Line}" VerticalAlignment="Center"/>
          <Track x:Name="PART_Track">
            <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource SlFill}" Command="Slider.DecreaseLarge"/></Track.DecreaseRepeatButton>
            <Track.Thumb><Thumb Style="{StaticResource SlThumb}"/></Track.Thumb>
            <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="Slider.IncreaseLarge"/></Track.IncreaseRepeatButton>
          </Track>
        </Grid>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ProgressBar">
      <Setter Property="Height" Value="4"/><Setter Property="Minimum" Value="0"/><Setter Property="Maximum" Value="100"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ProgressBar">
        <Grid>
          <Border x:Name="PART_Track" CornerRadius="2" Background="{Line}"/>
          <Border x:Name="PART_Indicator" CornerRadius="2" Background="{Accent}" HorizontalAlignment="Left"/>
        </Grid>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="{Field}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="CaretBrush" Value="{Ink}"/><Setter Property="Padding" Value="8,0"/><Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6">
          <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="ComboToggle" TargetType="ToggleButton">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ToggleButton">
        <Border x:Name="B" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6">
          <TextBlock Text="&#xE70D;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="{Soft}" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,10,0"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Height" Value="32"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBox">
        <Grid>
          <ToggleButton Style="{StaticResource ComboToggle}" Focusable="False" ClickMode="Press"
                        IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}"/>
          <ContentPresenter Content="{TemplateBinding SelectionBoxItem}" Margin="10,0,28,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
          <Popup IsOpen="{TemplateBinding IsDropDownOpen}" Placement="Bottom" AllowsTransparency="True" Focusable="False" PopupAnimation="Fade">
            <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4" Margin="0,4,0,0"
                    MinWidth="{Binding ActualWidth, RelativeSource={RelativeSource TemplatedParent}}">
              <ScrollViewer MaxHeight="420" VerticalScrollBarVisibility="Auto"><ItemsPresenter/></ScrollViewer>
            </Border>
          </Popup>
        </Grid>
        <ControlTemplate.Triggers><Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger></ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBoxItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,7" CornerRadius="4"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ListBoxItem">
      <Setter Property="Padding" Value="0"/><Setter Property="HorizontalContentAlignment" Value="Stretch"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,7" CornerRadius="6" Margin="0,0,0,2"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="RadioButton">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Margin" Value="0,8,0,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RadioButton">
        <StackPanel Orientation="Horizontal" Background="Transparent">
          <Border x:Name="Ring" Width="18" Height="18" CornerRadius="9" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" VerticalAlignment="Center">
            <Ellipse x:Name="Dot" Width="8" Height="8" Fill="{AccentInk}" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Margin="10,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Ring" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="Ring" Property="Background" Value="{Fill}"/><Setter TargetName="Ring" Property="BorderBrush" Value="{Fill}"/>
            <Setter TargetName="Dot" Property="Visibility" Value="Visible"/>
          </Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CheckBox">
        <StackPanel Orientation="Horizontal" Background="Transparent">
          <Border x:Name="Box" Width="18" Height="18" CornerRadius="4" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" VerticalAlignment="Center">
            <TextBlock x:Name="Tick" Text="&#xE73E;" FontFamily="Segoe MDL2 Assets" FontSize="11" Foreground="{AccentInk}" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Margin="10,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Box" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="Box" Property="Background" Value="{Fill}"/><Setter TargetName="Box" Property="BorderBrush" Value="{Fill}"/>
            <Setter TargetName="Tick" Property="Visibility" Value="Visible"/>
          </Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ContextMenu">
      <Setter Property="Background" Value="{Card}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ContextMenu">
        <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4"><StackPanel IsItemsHost="True"/></Border>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="MenuItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="MenuItem">
        <Border x:Name="Bd" Background="Transparent" CornerRadius="4" Padding="12,6"><ContentPresenter ContentSource="Header"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="Bd" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="Bd" Property="Opacity" Value="0.45"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="Separator">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Separator"><Border Height="1" Background="{Line}" Margin="6,4"/></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/><Setter Property="BorderThickness" Value="1"/><Setter Property="CornerRadius" Value="8"/>
    </Style>
    <Style x:Key="Section" TargetType="TextBlock">
      <Setter Property="FontSize" Value="13"/><Setter Property="FontWeight" Value="SemiBold"/><Setter Property="Foreground" Value="{Accent}"/><Setter Property="Margin" Value="0,18,0,6"/>
    </Style>
    <Style TargetType="ToolTip">
      <Setter Property="Background" Value="{Card}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
    </Style>
'@

#region MESSAGES
# ---------------------------------------------------------------------------
#  Messages and questions in the app's own look (not Windows' grey MessageBox)
# ---------------------------------------------------------------------------
$script:MessageXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="Height" Width="580" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,18,22,16">
    <TextBlock x:Name="MsgText" TextWrapping="Wrap" LineHeight="21"/>
    <CheckBox x:Name="MsgCheck" Margin="0,16,0,0" Visibility="Collapsed"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
      <Button x:Name="MsgYes" Style="{StaticResource Accent}" MinWidth="84" IsDefault="True"/>
      <Button x:Name="MsgNo" MinWidth="84" Margin="0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@

function Show-AppMessage {
    <# A message, or a question (with -NoText: $true for the first button). #>
    param([Parameter(Mandatory)][string]$Text, [string]$Title = $script:AppName, [string]$YesText = 'OK', [string]$NoText, [string]$CheckText,
          [Windows.Window]$Owner = $script:Window)
    $w = New-XamlWindow $script:MessageXaml $Owner
    if (-not $Owner) { $w.WindowStartupLocation = 'CenterScreen' }
    $w.Title = $Title
    $w.FindName('MsgText').Text = $Text
    $yes = $w.FindName('MsgYes'); $no = $w.FindName('MsgNo')
    $yes.Content = $YesText
    if ($NoText) { $no.Content = $NoText } else { $no.Visibility = 'Collapsed'; $yes.Margin = '0'; $yes.IsCancel = $true }
    $script:MsgAnswer = $false; $script:MsgChecked = $false
    $chk = $w.FindName('MsgCheck')
    if ($CheckText) { $chk.Content = $CheckText; $chk.Visibility = 'Visible' }
    $yes.Add_Click({ $script:MsgAnswer = $true; $script:MsgChecked = [bool]$chk.IsChecked; [Windows.Window]::GetWindow($this).Close() })
    $no.Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
    return $script:MsgAnswer
}
#endregion MESSAGES

#region ABOUT-BOX
# ---------------------------------------------------------------------------
#  About box (house style): logo, name, version, the one-line description,
#  the copyright and MIT licence, the repo link and where settings live.
# ---------------------------------------------------------------------------
$script:AboutXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="WidthAndHeight" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="13" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="24" MaxWidth="560">
    <StackPanel Orientation="Horizontal">
      <Image x:Name="AboutLogo" Width="64" Height="64" Margin="0,0,16,0" RenderOptions.BitmapScalingMode="HighQuality"/>
      <StackPanel VerticalAlignment="Center">
        <TextBlock x:Name="AboutName" FontSize="20" FontWeight="SemiBold" TextWrapping="Wrap"/>
        <TextBlock x:Name="AboutVersion" Foreground="{Soft}"/>
      </StackPanel>
    </StackPanel>
    <TextBlock x:Name="AboutDescription" TextWrapping="Wrap" Margin="0,14,0,0"/>
    <TextBlock x:Name="AboutData" TextWrapping="Wrap" Margin="0,10,0,0" Foreground="{Soft}"/>
    <TextBlock Margin="0,10,0,0"><Hyperlink x:Name="AboutRepo" Foreground="{Accent}"><Run x:Name="AboutRepoText"/></Hyperlink></TextBlock>
    <TextBlock x:Name="AboutCopyright" Margin="0,4,0,0" Foreground="{Soft}"/>
    <TextBlock x:Name="AboutCredit" Margin="0,4,0,0" Foreground="{Soft}" TextWrapping="Wrap"/>
    <Button x:Name="AboutClose" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,16,0,0" IsDefault="True" IsCancel="True"/>
  </StackPanel>
</Window>
'@

function Show-About {
    param([Windows.Window]$Owner)
    $w = New-XamlWindow $script:AboutXaml $Owner
    $w.Title = "About $script:AppName"
    $w.FindName('AboutLogo').Source       = Get-AssetImage 'Ringtone-Maker.png'
    $w.FindName('AboutName').Text         = $script:AppName
    $w.FindName('AboutVersion').Text      = "Version $script:AppVersion"
    $w.FindName('AboutDescription').Text  = "$script:Description."
    $w.FindName('AboutData').Text         = "Your settings and the list of ringtones you've made: $script:DataDir`nThe remembered song list: $script:LocalDir`nRingtones are saved in: $(Get-OutputFolder)"
    $w.FindName('AboutRepoText').Text     = $script:RepoUrl
    $w.FindName('AboutRepo').NavigateUri  = [Uri]$script:RepoUrl
    $w.FindName('AboutRepo').Add_RequestNavigate({ param($s, $e) Start-Process $e.Uri.AbsoluteUri; $e.Handled = $true })
    $w.FindName('AboutCopyright').Text    = "$script:Copyright  $script:Dot  MIT licence"
    $w.FindName('AboutCredit').Text       = "Uses FFmpeg (ffmpeg.org), which is free and installed separately. Songs belong to their makers: make ringtones from music you own, for your own phone."
    $w.FindName('AboutClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}
#endregion ABOUT-BOX

# ---------------------------------------------------------------------------
#  Help
# ---------------------------------------------------------------------------
$script:HelpText = @'
=== Getting started
## What it does
Ringtone Maker cuts any part of a song into a ringtone or an alert sound for your phone. Pick a song, drag the start and end marks over the part you want, listen to it, and save it as an iPhone ringtone (.m4r) or an Android one (.mp3). The song itself is never changed.
## Your songs
The list on the left shows the songs in your music folder (MP3, M4A, FLAC and WAV files, in all the folders inside it). Choose the folder the first time with Choose music folder, or later in Settings.
- Type in the box above the list to find a song by its name or its folder; Clear (or Esc) empties the box.
- Rescan reads the folder again after you've added songs.
- Open MP3 at the top opens a song from anywhere else. You can also drag a song file from File Explorer onto the window.

=== Cutting
## Picking the part you want
The song is drawn as a waveform: tall parts are loud, low parts are quiet, so you can often spot the chorus. The coloured part between the two marks is what the ringtone will be.
- Drag the Start and End marks with the mouse. Or drag across the waveform to pick a new part.
- Click anywhere on the waveform to move the play line there, and double-click to play from there.
- Start, End and Length show the times as minutes, seconds and tenths (such as 1:23.4). You can type a time into any of them and press Enter: typing a Length moves the End mark.
- The small arrow buttons move a mark a tenth of a second at a time.
- Set start [ and Set end ] put a mark where the play line is, which is the easy way to catch the right moment while you listen.
## Listening
- Play selection plays just the part between the marks, with the fades, so you hear what the ringtone will sound like.
- Play from start mark plays on from the start mark to the end of the song.
- Stop stops it, and the play line stays where it stopped.
## Fades and volume
- Fade in makes the ringtone start quietly and grow to full volume over that many seconds; Fade out makes it die away at the end. The coloured waveform shows the fades. Leave a fade at 0 to have none.
- Make it louder (evens out the volume) brings quiet songs up to the level of most ringtones, so you hear it in a pocket. (You hear the difference in the saved ringtone, not in Play selection.)
## Keyboard
- Space: play the selection, or stop.
- [ puts the start mark at the play line, ] puts the end mark there.
- F1: this Help.
(Keys don't work while you're typing in a box; press Enter or Tab to leave it.)

=== Saving
## Saving the ringtone
Choose iPhone (.m4r) or Android (.mp3), then click Save ringtone. The name starts as the song's title, and the folder is your ringtones folder (the Ringtones folder in your Documents unless you choose another in Settings).
- iPhones only use ringtones up to 40 seconds long. If the part you picked is longer, Ringtone Maker says so and offers to make it 40 seconds from the start mark.
- Android phones take any length, but 30 seconds or less suits most of them.
- Alert and message sounds are best kept to a few seconds.
## Putting it on your phone
- iPhone: connect it to the PC, open Apple's Apple Devices app (or iTunes), and drag the .m4r file onto your iPhone in the list on the left. It then shows in Settings, Sounds and Haptics, Ringtone on the phone.
- Android: connect it to the PC with a cable, open the phone in File Explorer, and copy the .mp3 into its Ringtones folder (or Notifications for alert sounds). Then choose it in the phone's Settings, Sound.
## Ringtones made
Every ringtone you save is listed at the bottom.
- Click the play button beside one to hear it.
- Open opens it in the program Windows uses for that kind of file, and Show in folder shows it in File Explorer.
- Remove from list takes it off the list and leaves the file where it is.
- Move to Recycle Bin asks first, then moves the file to the Recycle Bin (never deletes it outright), so you can Restore it from there if you change your mind.
- Open ringtones folder shows your ringtones folder in File Explorer.
- Right-click a ringtone for the same choices. Open the song it came from opens that song again, so you can change the marks and make another ringtone from it. Remove from list (keep the file) is the same as Remove from list.

=== More
## FFmpeg
Ringtone Maker uses FFmpeg, a free program, to read songs and to make ringtones. If it isn't on your PC, a bar at the top says so: Install FFmpeg opens a window that installs it with winget (Windows' own app installer), which takes a minute or two. When that window says it has finished, close it and click Look again.
## Settings
- Your music folder, and your ringtones folder (Browse picks one; Open shows it; Clear goes back to the one it started with).
- Whether FFmpeg was found.
- The look: Light, Dark or the same as Windows (the start setting), used from the next start.
- Settings stays open after Save; Close shuts it.
## Where your settings are kept
Your settings and the list of ringtones you've made are kept on this PC in %APPDATA%\Ringtone Maker (settings.json and ringtones.json). The remembered song list is in %LOCALAPPDATA%\Ringtone Maker. About shows the full paths. Ringtone Maker doesn't use the internet: everything happens on your PC.
'@

function Show-Help {
    <# Help, one page per topic (buttons along the top). -Topic opens a page, such as More. #>
    param([string]$Topic = 'Getting started', $Owner = $script:Window)
    $x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1100" Height="880" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14.5" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel Margin="24,18,24,16">
    <WrapPanel x:Name="HelpTabs" DockPanel.Dock="Top" Margin="0,0,0,14"/>
    <Button x:Name="HelpClose" DockPanel.Dock="Bottom" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,14,0,0" IsCancel="True" IsDefault="True"/>
    <Border BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="0,10,0,0">
      <ScrollViewer x:Name="HelpScroll" VerticalScrollBarVisibility="Auto"><StackPanel x:Name="HelpHost" Margin="0,0,14,0" MaxWidth="880" HorizontalAlignment="Left"/></ScrollViewer>
    </Border>
  </DockPanel>
</Window>
'@
    $w = New-XamlWindow $x $Owner
    $w.Title = "$script:AppName Help"
    $pages = [ordered]@{}
    $name = ''
    foreach ($line in ($script:HelpText -split "`r?`n")) {
        if ($line -match '^=== (.+)$') { $name = $Matches[1]; $pages[$name] = New-Object System.Collections.Generic.List[string]; continue }
        if ($name) { $pages[$name].Add($line) }
    }
    $state = @{ Window = $w; Pages = $pages; Host = $w.FindName('HelpHost'); Scroll = $w.FindName('HelpScroll'); Tabs = $w.FindName('HelpTabs'); Buttons = @{} }
    $state.Show = {
        param($st, [string]$Page)
        $hostPanel = $st.Host
        $hostPanel.Children.Clear()
        foreach ($k in $st.Buttons.Keys) {
            $b = $st.Buttons[$k]
            if ($k -eq $Page) { $b.Style = $st.Window.FindResource('Accent') } else { $b.ClearValue([Windows.FrameworkElement]::StyleProperty) }
        }
        $title = New-Object Windows.Controls.TextBlock
        $title.Text = $Page; $title.FontSize = 22; $title.FontWeight = 'SemiBold'; $title.Margin = '0,0,0,4'
        [void]$hostPanel.Children.Add($title)
        foreach ($line in $st.Pages[$Page]) {
            if (-not $line.Trim()) { continue }
            $tb = New-Object Windows.Controls.TextBlock
            $tb.TextWrapping = 'Wrap'; $tb.LineHeight = 22
            if ($line -match '^## (.+)$') {
                $tb.Text = $Matches[1]; $tb.FontWeight = 'SemiBold'; $tb.FontSize = 16; $tb.Foreground = Get-Brush 'Accent'; $tb.Margin = '0,16,0,6'
                [void]$hostPanel.Children.Add($tb); continue
            }
            $mark = ''
            if ($line -match '^(\d+)\. (.+)$') { $mark = "$($Matches[1])."; $line = $Matches[2] }
            elseif ($line -match '^- (.+)$') { $mark = [string][char]0x2022; $line = $Matches[1] }
            if ($mark) {
                $row = New-Object Windows.Controls.DockPanel
                $row.Margin = '6,2,0,4'
                $m = New-Object Windows.Controls.TextBlock
                $m.Text = $mark; $m.Width = 26; $m.Foreground = Get-Brush 'Accent'; $m.FontWeight = 'SemiBold'; $m.LineHeight = 22
                [Windows.Controls.DockPanel]::SetDock($m, 'Left')
                $tb.Text = $line
                [void]$row.Children.Add($m); [void]$row.Children.Add($tb)
                [void]$hostPanel.Children.Add($row); continue
            }
            $tb.Text = $line; $tb.Margin = '0,0,0,6'
            [void]$hostPanel.Children.Add($tb)
        }
        $st.Scroll.ScrollToTop()
    }
    foreach ($p in $pages.Keys) {
        $b = New-Object Windows.Controls.Button
        $b.Content = $p; $b.Margin = '0,0,8,8'; $b.MinWidth = 90; $b.Tag = @{ St = $state; Page = $p }
        $b.Add_Click({ & $this.Tag.St.Show $this.Tag.St $this.Tag.Page })
        $state.Buttons[$p] = $b
        [void]$state.Tabs.Children.Add($b)
    }
    if (-not $pages.Contains($Topic)) { $Topic = @($pages.Keys)[0] }
    & $state.Show $state $Topic
    $w.FindName('HelpClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}


#region FORMS
# ---------------------------------------------------------------------------
#  FFmpeg missing: say so in plain words and offer to install it with winget.
# ---------------------------------------------------------------------------
function Install-FFmpeg {
    param([Windows.Window]$Owner = $script:Window)
    if (-not (Get-Command winget.exe -ErrorAction SilentlyContinue)) {
        [void](Show-AppMessage "Ringtone Maker needs FFmpeg, a free program, to read songs and make ringtones.`n`nWindows' app installer (winget) isn't on this PC, so it can't install FFmpeg for you. Download a Windows build of FFmpeg from https://ffmpeg.org/download.html, unzip it, and add its bin folder to your PATH. Then click Look again." -Title 'FFmpeg is needed' -Owner $Owner)
        return
    }
    $ok = Show-AppMessage ("Ringtone Maker needs FFmpeg, a free program, to read songs and make ringtones. It isn't on this PC yet.`n`n" +
        "Install it now? A window opens and Windows' own app installer (winget) downloads and installs FFmpeg (the Gyan.FFmpeg package). It takes a minute or two, and you may be asked to agree to winget's terms the first time.`n`n" +
        "When the window says it has finished, close it and click Look again.") -Title 'Install FFmpeg' -YesText 'Install FFmpeg' -NoText 'Not now' -Owner $Owner
    if (-not $ok) { return }
    Start-Process -FilePath 'powershell.exe' -ArgumentList '-NoProfile -NoExit -Command "winget install --id Gyan.FFmpeg -e --accept-package-agreements; Write-Host; Write-Host ''When it has finished, close this window and click Look again in Ringtone Maker.''"'
    Set-Status 'Installing FFmpeg in another window. When it has finished, click Look again.'
}

function Update-FFmpeg {
    <# Looks for FFmpeg again (after installing it). #>
    $script:FFmpeg = Find-FFmpeg
    $ui = $script:UI
    if ($ui) { $ui.PanelFfmpeg.Visibility = if ($script:FFmpeg) { 'Collapsed' } else { 'Visible' } }
    if ($script:FFmpeg) {
        Write-AppLog "FFmpeg: $script:FFmpeg"
        Set-Status "FFmpeg found: $script:FFmpeg" 'Good'
        if ($script:Song -and -not $script:Song.Ready) { Open-Song $script:Song.Path }
    } else { Set-Status "FFmpeg still isn't found. When the install window says it has finished, click Look again." 'Warn' }
    return [bool]$script:FFmpeg
}

# ---------------------------------------------------------------------------
#  Settings: stays open after Save (house rule); Cancel becomes Close.
# ---------------------------------------------------------------------------
$script:SettingsXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="760" SizeToContent="Height" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,8,22,16">
    <TextBlock Text="Your music folder" Style="{StaticResource Section}"/>
    <DockPanel>
      <Button x:Name="StMusicOpen" DockPanel.Dock="Right" Content="Open" Style="{StaticResource Small}" Margin="6,0,0,0" ToolTip="Show the folder in File Explorer"/>
      <Button x:Name="StMusicBrowse" DockPanel.Dock="Right" Content="Browse" Style="{StaticResource Small}" Margin="6,0,0,0" ToolTip="Pick the folder"/>
      <Button x:Name="StMusicClear" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="6,0,0,0" ToolTip="Empty the box (no song list)"/>
      <TextBox x:Name="StMusic" Height="32"/>
    </DockPanel>
    <TextBlock x:Name="StMusicInfo" Foreground="{Soft}" FontSize="12.5" TextWrapping="Wrap" Margin="0,6,0,0"/>
    <TextBlock Text="Where ringtones are saved" Style="{StaticResource Section}"/>
    <DockPanel>
      <Button x:Name="StOutOpen" DockPanel.Dock="Right" Content="Open" Style="{StaticResource Small}" Margin="6,0,0,0" ToolTip="Show the folder in File Explorer"/>
      <Button x:Name="StOutBrowse" DockPanel.Dock="Right" Content="Browse" Style="{StaticResource Small}" Margin="6,0,0,0" ToolTip="Pick the folder"/>
      <Button x:Name="StOutClear" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="6,0,0,0" ToolTip="Empty the box (back to the Ringtones folder in your Documents)"/>
      <TextBox x:Name="StOut" Height="32"/>
    </DockPanel>
    <TextBlock x:Name="StOutInfo" Foreground="{Soft}" FontSize="12.5" TextWrapping="Wrap" Margin="0,6,0,0"/>
    <TextBlock Text="FFmpeg" Style="{StaticResource Section}"/>
    <DockPanel>
      <Button x:Name="StFfInstall" DockPanel.Dock="Right" Content="Install FFmpeg" Style="{StaticResource Small}" Margin="6,0,0,0"/>
      <Button x:Name="StFfAgain" DockPanel.Dock="Right" Content="Look again" Style="{StaticResource Small}" Margin="6,0,0,0"/>
      <TextBlock x:Name="StFfInfo" TextWrapping="Wrap" VerticalAlignment="Center" FontSize="12.5"/>
    </DockPanel>
    <TextBlock Text="Look" Style="{StaticResource Section}"/>
    <StackPanel Orientation="Horizontal">
      <RadioButton x:Name="StLight" Content="Light" GroupName="Look" Margin="0,4,22,0"/>
      <RadioButton x:Name="StDark" Content="Dark" GroupName="Look" Margin="0,4,22,0"/>
      <RadioButton x:Name="StSystem" Content="The same as Windows" GroupName="Look" Margin="0,4,0,0"/>
    </StackPanel>
    <TextBlock Text="The look is used the next time the app starts." Foreground="{Soft}" FontSize="12" Margin="0,10,0,0"/>
    <DockPanel Margin="0,20,0,0">
      <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
        <Button x:Name="BtnSave" Content="Save" Style="{StaticResource Accent}" MinWidth="90" IsDefault="True"/>
        <Button x:Name="BtnCancel" Content="Cancel" MinWidth="90" Margin="0" IsCancel="True"/>
      </StackPanel>
      <TextBlock x:Name="StMessage" VerticalAlignment="Center" TextWrapping="Wrap" Margin="0,0,12,0"/>
    </DockPanel>
  </StackPanel>
</Window>
'@

function Show-Settings {
    $w = New-XamlWindow $script:SettingsXaml $script:Window
    $w.Title = 'Settings'
    $f = @{}
    foreach ($n in 'StMusic', 'StMusicInfo', 'StMusicOpen', 'StMusicBrowse', 'StMusicClear', 'StOut', 'StOutInfo', 'StOutOpen', 'StOutBrowse', 'StOutClear',
                   'StFfInstall', 'StFfAgain', 'StFfInfo', 'StLight', 'StDark', 'StSystem', 'StMessage', 'BtnSave', 'BtnCancel') { $f[$n] = $w.FindName($n) }
    $f.StMusic.Text = [string]$script:Settings.MusicFolder
    $f.StOut.Text = [string]$script:Settings.OutputFolder
    switch ($script:Settings.Look) { 'Dark' { $f.StDark.IsChecked = $true } 'Light' { $f.StLight.IsChecked = $true } default { $f.StSystem.IsChecked = $true } }
    $say = { param([string]$Text, [string]$Tone = 'Good') $f.StMessage.Foreground = Get-Brush $Tone; $f.StMessage.Text = $Text }
    $ffInfo = {
        if ($script:FFmpeg) { $f.StFfInfo.Foreground = Get-Brush 'Soft'; $f.StFfInfo.Text = "Found: $script:FFmpeg"; $f.StFfInstall.Visibility = 'Collapsed' }
        else { $f.StFfInfo.Foreground = Get-Brush 'Warn'; $f.StFfInfo.Text = "Not found. It's free, and Ringtone Maker needs it to read songs and make ringtones."; $f.StFfInstall.Visibility = 'Visible' }
    }
    & $ffInfo
    $musicInfo = {
        $t = $f.StMusic.Text.Trim()
        $f.StMusicClear.IsEnabled = [bool]$f.StMusic.Text
        if (-not $t) { $f.StMusicInfo.Foreground = Get-Brush 'Soft'; $f.StMusicInfo.Text = 'Empty, so there is no song list. You can still open songs with Open MP3.'; return }
        $full = [Environment]::ExpandEnvironmentVariables($t)
        if (-not [IO.Path]::IsPathRooted($full)) { $f.StMusicInfo.Foreground = Get-Brush 'Bad'; $f.StMusicInfo.Text = 'Give the whole path, such as M:\Music.'; return }
        if (Test-Path -LiteralPath $full -PathType Container) { $f.StMusicInfo.Foreground = Get-Brush 'Soft'; $f.StMusicInfo.Text = 'Songs in this folder and every folder inside it are listed.' }
        else { $f.StMusicInfo.Foreground = Get-Brush 'Warn'; $f.StMusicInfo.Text = "That folder can't be found." }
    }
    $outInfo = {
        $t = $f.StOut.Text.Trim()
        $f.StOutClear.IsEnabled = [bool]$f.StOut.Text
        if (-not $t) { $f.StOutInfo.Foreground = Get-Brush 'Soft'; $f.StOutInfo.Text = "Empty, so ringtones go in $(Get-DefaultOutputFolder)."; return }
        $full = [Environment]::ExpandEnvironmentVariables($t)
        if (-not [IO.Path]::IsPathRooted($full)) { $f.StOutInfo.Foreground = Get-Brush 'Bad'; $f.StOutInfo.Text = 'Give the whole path, such as M:\Ringtones.'; return }
        if (Test-Path -LiteralPath $full -PathType Container) { $f.StOutInfo.Foreground = Get-Brush 'Soft'; $f.StOutInfo.Text = 'The Save box starts in this folder.' }
        else { $f.StOutInfo.Foreground = Get-Brush 'Warn'; $f.StOutInfo.Text = "That folder isn't there yet: it's made when you save your first ringtone." }
    }
    & $musicInfo; & $outInfo
    $f.StMusic.Add_TextChanged({ & $musicInfo; $f.StMessage.Text = '' })
    $f.StOut.Add_TextChanged({ & $outInfo; $f.StMessage.Text = '' })
    $f.StMusicClear.Add_Click({ $f.StMusic.Clear(); [void]$f.StMusic.Focus() })
    $f.StOutClear.Add_Click({ $f.StOut.Clear(); [void]$f.StOut.Focus() })
    $f.StMusicBrowse.Add_Click({
            $dlg = New-Object HomeTools.FolderDialog
            $dlg.Description = 'Pick your music folder'
            $cur = $f.StMusic.Text.Trim()
            $dlg.SelectedPath = if ($cur) { [Environment]::ExpandEnvironmentVariables($cur) } else { [Environment]::GetFolderPath('MyMusic') }
            if ($dlg.ShowDialog($w) -eq 'OK' -and $dlg.SelectedPath) { $f.StMusic.Text = $dlg.SelectedPath }
        })
    $f.StOutBrowse.Add_Click({
            $dlg = New-Object HomeTools.FolderDialog
            $dlg.Description = 'Pick the folder for your ringtones'
            $cur = $f.StOut.Text.Trim()
            $dlg.SelectedPath = if ($cur) { [Environment]::ExpandEnvironmentVariables($cur) } else { Get-DefaultOutputFolder }
            if ($dlg.ShowDialog($w) -eq 'OK' -and $dlg.SelectedPath) { $f.StOut.Text = $dlg.SelectedPath }
        })
    $openFolder = {
        param([string]$Text, [string]$Default)
        $p = if ($Text.Trim()) { [Environment]::ExpandEnvironmentVariables($Text.Trim()) } else { $Default }
        if ($p -and (Test-Path -LiteralPath $p -PathType Container)) { Start-Process -FilePath 'explorer.exe' -ArgumentList "`"$p`"" }
        else { & $say "That folder isn't there yet." 'Warn' }
    }
    $f.StMusicOpen.Add_Click({ & $openFolder $f.StMusic.Text '' })
    $f.StOutOpen.Add_Click({ & $openFolder $f.StOut.Text (Get-DefaultOutputFolder) })
    $f.StFfInstall.Add_Click({ Install-FFmpeg -Owner $w })
    $f.StFfAgain.Add_Click({ [void](Update-FFmpeg); & $ffInfo })
    foreach ($c in $f.StLight, $f.StDark, $f.StSystem) { $c.Add_Click({ $f.StMessage.Text = '' }) }
    $f.BtnCancel.Add_Click({ $w.Close() })
    $f.BtnSave.Add_Click({
            Invoke-Safely {
                $m = $f.StMusic.Text.Trim(); $o = $f.StOut.Text.Trim()
                foreach ($t in $m, $o) {
                    if ($t -and -not [IO.Path]::IsPathRooted([Environment]::ExpandEnvironmentVariables($t))) { & $say 'A folder needs a whole path, such as M:\Music.' 'Bad'; return }
                }
                $oldMusic = Get-MusicFolder
                $script:Settings.MusicFolder = $m
                $script:Settings.OutputFolder = $o
                $script:Settings.Look = if ($f.StDark.IsChecked) { 'Dark' } elseif ($f.StLight.IsChecked) { 'Light' } else { 'System' }
                Save-AppSetting
                $msg = 'Saved.'
                if ((Get-MusicFolder) -ne $oldMusic) { $msg += ' Reading the songs in the new music folder.'; Start-SongScan -Fresh }
                if ($script:Settings.Look -ne $script:StartLook) { $msg += ' The new look is used the next time the app starts.' }
                & $say $msg
                $f.BtnCancel.Content = 'Close'
            }
        })
    [void]$w.ShowDialog()
}
#endregion FORMS


#region SCREEN
# ---------------------------------------------------------------------------
#  Main window: your songs on the left, the song drawn as a waveform with its
#  marks, fades and Save in the middle, and the ringtones made underneath.
# ---------------------------------------------------------------------------
$mainXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1620" Height="1080" MinWidth="1240" MinHeight="880" WindowStartupLocation="CenterScreen" AllowDrop="True"
        FontFamily="Segoe UI" FontSize="14" Background="{Page}" Foreground="{Ink}">
  <Window.Resources>
STYLES
    <Style x:Key="SongItem" TargetType="ListBoxItem">
      <Setter Property="Cursor" Value="Hand"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="HorizontalContentAlignment" Value="Stretch"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="B" Background="Transparent" CornerRadius="6" Padding="10,6" Margin="0,0,0,2"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="MadeItem" TargetType="ListBoxItem">
      <Setter Property="Cursor" Value="Hand"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="HorizontalContentAlignment" Value="Stretch"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="B" Background="Transparent" BorderBrush="{Line}" BorderThickness="0,0,0,1" Padding="6,6,8,6"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Nudge" TargetType="Button" BasedOn="{StaticResource Small}">
      <Setter Property="FontFamily" Value="Segoe MDL2 Assets"/><Setter Property="FontSize" Value="10"/><Setter Property="Padding" Value="8,8"/><Setter Property="Margin" Value="0"/>
    </Style>
    <Style x:Key="TimeBox" TargetType="TextBox" BasedOn="{StaticResource {x:Type TextBox}}">
      <Setter Property="Width" Value="86"/><Setter Property="Height" Value="32"/><Setter Property="Margin" Value="4,0"/><Setter Property="HorizontalContentAlignment" Value="Center"/>
      <Setter Property="FontFamily" Value="Consolas, Segoe UI"/><Setter Property="FontSize" Value="15"/>
    </Style>
    <Style x:Key="Label" TargetType="TextBlock">
      <Setter Property="Foreground" Value="{Soft}"/><Setter Property="VerticalAlignment" Value="Center"/><Setter Property="Margin" Value="0,0,6,0"/>
    </Style>
  </Window.Resources>
  <DockPanel x:Name="Root">
    <!-- Top: name and Open MP3 -->
    <Border DockPanel.Dock="Top" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,0,0,1" Padding="18,12">
      <DockPanel>
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnOpen" Style="{StaticResource Accent}" Margin="0" ToolTip="Open a song from anywhere: MP3, M4A, FLAC or WAV">
            <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE8E5;" FontFamily="Segoe MDL2 Assets" FontSize="13" VerticalAlignment="Center" Margin="0,1,8,0"/><TextBlock Text="Open MP3..."/></StackPanel>
          </Button>
        </StackPanel>
        <StackPanel Orientation="Horizontal">
          <Image x:Name="ImgLogo" Width="36" Height="36" Margin="0,0,12,0" RenderOptions.BitmapScalingMode="HighQuality"/>
          <StackPanel VerticalAlignment="Center">
            <TextBlock Text="Ringtone Maker" FontSize="20" FontWeight="SemiBold"/>
            <TextBlock x:Name="TxtSummary" Foreground="{Soft}" FontSize="12"/>
          </StackPanel>
        </StackPanel>
      </DockPanel>
    </Border>

    <!-- Bottom: status and buttons -->
    <Border DockPanel.Dock="Bottom" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="18,8">
      <DockPanel VerticalAlignment="Center">
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnSettings" Content="Settings" Style="{StaticResource Small}"/>
          <Button x:Name="BtnHelp" Content="Help" Style="{StaticResource Small}" ToolTip="F1"/>
          <Button x:Name="BtnAbout" Content="About" Style="{StaticResource Small}" Margin="0"/>
        </StackPanel>
        <TextBlock x:Name="TxtStatus" VerticalAlignment="Center" TextTrimming="CharacterEllipsis" Foreground="{Soft}" Margin="0,0,16,0"/>
      </DockPanel>
    </Border>

    <Grid Margin="16">
      <Grid.ColumnDefinitions><ColumnDefinition Width="430"/><ColumnDefinition Width="16"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>

      <!-- Left: your songs -->
      <Border Grid.Column="0" Style="{StaticResource Card}" Padding="12">
        <DockPanel>
          <DockPanel DockPanel.Dock="Top" Margin="2,0,0,8">
            <Button x:Name="BtnRescan" DockPanel.Dock="Right" Content="Rescan" Style="{StaticResource Small}" Margin="0" ToolTip="Read the music folder again (after you've added songs)"/>
            <TextBlock Text="Your songs" FontSize="16" FontWeight="SemiBold" VerticalAlignment="Center"/>
          </DockPanel>
          <DockPanel DockPanel.Dock="Top" Margin="0,0,0,8">
            <Button x:Name="BtnClearSearch" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="6,0,0,0" IsEnabled="False" ToolTip="Empty the search box (Esc)"/>
            <Grid>
              <TextBox x:Name="TxtSearch" Height="34"/>
              <TextBlock x:Name="TxtSearchHint" Text="Find a song or folder" Foreground="{Soft}" Margin="11,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
            </Grid>
          </DockPanel>
          <TextBlock x:Name="TxtSongCount" DockPanel.Dock="Bottom" Foreground="{Soft}" FontSize="12.5" Margin="2,8,0,0" TextWrapping="Wrap"/>
          <Grid>
            <ListBox x:Name="LstSongs" Background="Transparent" BorderThickness="0" ItemContainerStyle="{StaticResource SongItem}"
                     ScrollViewer.HorizontalScrollBarVisibility="Disabled" VirtualizingPanel.IsVirtualizing="True" VirtualizingPanel.VirtualizationMode="Recycling">
              <ListBox.ItemTemplate><DataTemplate>
                <StackPanel ToolTip="{Binding Path}">
                  <TextBlock Text="{Binding Name}" TextTrimming="CharacterEllipsis"/>
                  <TextBlock Text="{Binding Folder}" Foreground="{Soft}" FontSize="12" TextTrimming="CharacterEllipsis"/>
                </StackPanel>
              </DataTemplate></ListBox.ItemTemplate>
            </ListBox>
            <StackPanel x:Name="PanelNoFolder" VerticalAlignment="Center" Margin="16,0" Visibility="Collapsed">
              <TextBlock Text="&#xE8D6;" FontFamily="Segoe MDL2 Assets" FontSize="34" Foreground="{Accent}" HorizontalAlignment="Center"/>
              <TextBlock Text="Choose your music folder to list your songs here." TextWrapping="Wrap" TextAlignment="Center" Margin="0,12,0,0"/>
              <TextBlock Text="Or open any song with Open MP3 at the top." TextWrapping="Wrap" TextAlignment="Center" Foreground="{Soft}" FontSize="12.5" Margin="0,6,0,14"/>
              <Button x:Name="BtnChooseMusic" Content="Choose music folder..." Style="{StaticResource Accent}" HorizontalAlignment="Center" Margin="0"/>
            </StackPanel>
          </Grid>
        </DockPanel>
      </Border>

      <!-- Right: the editor and the ringtones made -->
      <Grid Grid.Column="2">
        <Grid.RowDefinitions><RowDefinition Height="*" MinHeight="520"/><RowDefinition Height="16"/><RowDefinition Height="0.38*" MinHeight="130" MaxHeight="270"/></Grid.RowDefinitions>

        <Border Grid.Row="0" Style="{StaticResource Card}" Padding="18,14">
          <DockPanel>
            <!-- FFmpeg missing -->
            <Border x:Name="PanelFfmpeg" DockPanel.Dock="Top" Background="{Band}" BorderBrush="{Warn}" BorderThickness="1" CornerRadius="6" Padding="14,10" Margin="0,0,0,12" Visibility="Collapsed">
              <DockPanel>
                <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
                  <Button x:Name="BtnInstallFfmpeg" Content="Install FFmpeg" Style="{StaticResource SmallAccent}"/>
                  <Button x:Name="BtnFfmpegAgain" Content="Look again" Style="{StaticResource Small}" Margin="0"/>
                </StackPanel>
                <TextBlock TextWrapping="Wrap" VerticalAlignment="Center" Margin="0,0,14,0" Text="FFmpeg isn't on this PC (or wasn't found). It's free, and Ringtone Maker needs it to read songs and make ringtones. Install FFmpeg installs it with winget, Windows' own app installer; when it has finished, click Look again."/>
              </DockPanel>
            </Border>

            <!-- The song's name -->
            <StackPanel DockPanel.Dock="Top" Margin="0,0,0,10">
              <TextBlock x:Name="TxtSongTitle" Text="No song open" FontSize="22" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
              <TextBlock x:Name="TxtSongInfo" Text="Pick a song on the left, or click Open MP3." Foreground="{Soft}" TextTrimming="CharacterEllipsis"/>
            </StackPanel>

            <!-- Controls under the waveform -->
            <StackPanel x:Name="PanelControls" DockPanel.Dock="Bottom" IsEnabled="False">
              <!-- Play -->
              <DockPanel Margin="0,10,0,0">
                <TextBlock x:Name="TxtPlayPos" DockPanel.Dock="Right" Foreground="{Soft}" VerticalAlignment="Center" FontFamily="Consolas, Segoe UI" FontSize="14"/>
                <StackPanel Orientation="Horizontal">
                  <Button x:Name="BtnPlaySel" Style="{StaticResource Accent}" ToolTip="Play just the part between the marks, with the fades (Space)">
                    <StackPanel Orientation="Horizontal"><TextBlock x:Name="TxtPlaySelGlyph" Text="&#xE768;" FontFamily="Segoe MDL2 Assets" FontSize="12" VerticalAlignment="Center" Margin="0,1,8,0"/><TextBlock Text="Play selection"/></StackPanel>
                  </Button>
                  <Button x:Name="BtnPlayStart" ToolTip="Play from the start mark on to the end of the song">
                    <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE893;" FontFamily="Segoe MDL2 Assets" FontSize="12" VerticalAlignment="Center" Margin="0,1,8,0"/><TextBlock Text="Play from start mark"/></StackPanel>
                  </Button>
                  <Button x:Name="BtnStop" ToolTip="Stop (Space)">
                    <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE71A;" FontFamily="Segoe MDL2 Assets" FontSize="12" VerticalAlignment="Center" Margin="0,1,8,0"/><TextBlock Text="Stop"/></StackPanel>
                  </Button>
                </StackPanel>
              </DockPanel>

              <!-- Marks -->
              <WrapPanel Margin="0,14,0,0">
                <StackPanel Orientation="Horizontal" Margin="0,0,26,6">
                  <TextBlock Text="Start" Style="{StaticResource Label}" Width="40"/>
                  <Button x:Name="BtnStartBack" Style="{StaticResource Nudge}" Content="&#xE76B;" ToolTip="Start a tenth of a second sooner"/>
                  <TextBox x:Name="TxtStart" Style="{StaticResource TimeBox}" ToolTip="Type a time such as 1:23.4 and press Enter"/>
                  <Button x:Name="BtnStartFwd" Style="{StaticResource Nudge}" Content="&#xE76C;" ToolTip="Start a tenth of a second later"/>
                  <Button x:Name="BtnSetStart" Content="Set start  [" Style="{StaticResource Small}" Margin="8,0,0,0" ToolTip="Put the start mark at the play line ([ key)"/>
                </StackPanel>
                <StackPanel Orientation="Horizontal" Margin="0,0,26,6">
                  <TextBlock Text="End" Style="{StaticResource Label}" Width="32"/>
                  <Button x:Name="BtnEndBack" Style="{StaticResource Nudge}" Content="&#xE76B;" ToolTip="End a tenth of a second sooner"/>
                  <TextBox x:Name="TxtEnd" Style="{StaticResource TimeBox}" ToolTip="Type a time such as 1:53.4 and press Enter"/>
                  <Button x:Name="BtnEndFwd" Style="{StaticResource Nudge}" Content="&#xE76C;" ToolTip="End a tenth of a second later"/>
                  <Button x:Name="BtnSetEnd" Content="Set end  ]" Style="{StaticResource Small}" Margin="8,0,0,0" ToolTip="Put the end mark at the play line (] key)"/>
                </StackPanel>
                <StackPanel Orientation="Horizontal" Margin="0,0,0,6">
                  <TextBlock Text="Length" Style="{StaticResource Label}"/>
                  <TextBox x:Name="TxtLength" Style="{StaticResource TimeBox}" ToolTip="Type a length such as 30 or 0:25.5 and press Enter: the end mark moves"/>
                </StackPanel>
              </WrapPanel>

              <!-- Fades -->
              <WrapPanel Margin="0,8,0,0">
                <StackPanel Orientation="Horizontal" Margin="0,0,30,6">
                  <TextBlock Text="Fade in" Style="{StaticResource Label}"/>
                  <Slider x:Name="SldFadeIn" Width="170" Minimum="0" Maximum="10" TickFrequency="0.5" IsSnapToTickEnabled="True" VerticalAlignment="Center"/>
                  <TextBlock x:Name="TxtFadeIn" Width="52" Margin="10,0,0,0" VerticalAlignment="Center"/>
                </StackPanel>
                <StackPanel Orientation="Horizontal" Margin="0,0,30,6">
                  <TextBlock Text="Fade out" Style="{StaticResource Label}"/>
                  <Slider x:Name="SldFadeOut" Width="170" Minimum="0" Maximum="10" TickFrequency="0.5" IsSnapToTickEnabled="True" VerticalAlignment="Center"/>
                  <TextBlock x:Name="TxtFadeOut" Width="52" Margin="10,0,0,0" VerticalAlignment="Center"/>
                </StackPanel>
                <CheckBox x:Name="ChkLouder" Content="Make it louder (evens out the volume)" VerticalAlignment="Center" Margin="0,0,0,6"
                          ToolTip="Brings quiet songs up to the level of most ringtones, so you hear it in a pocket"/>
              </WrapPanel>

              <!-- Save -->
              <Border Background="{Band}" CornerRadius="8" Padding="14,10" Margin="0,12,0,0">
                <DockPanel>
                  <Button x:Name="BtnSave" DockPanel.Dock="Right" Style="{StaticResource Accent}" Margin="0" Padding="22,10" FontSize="15" VerticalAlignment="Center">
                    <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE74E;" FontFamily="Segoe MDL2 Assets" FontSize="14" VerticalAlignment="Center" Margin="0,1,10,0"/><TextBlock Text="Save ringtone..."/></StackPanel>
                  </Button>
                  <StackPanel VerticalAlignment="Center">
                    <StackPanel Orientation="Horizontal">
                      <TextBlock Text="For" Style="{StaticResource Label}" Margin="0,0,14,0"/>
                      <RadioButton x:Name="RbIphone" Content="iPhone (.m4r)" GroupName="Kind" Margin="0,0,22,0"/>
                      <RadioButton x:Name="RbAndroid" Content="Android (.mp3)" GroupName="Kind" Margin="0"/>
                    </StackPanel>
                    <TextBlock x:Name="TxtKindInfo" FontSize="12.5" Foreground="{Soft}" TextWrapping="Wrap" Margin="0,6,12,0"/>
                  </StackPanel>
                </DockPanel>
              </Border>
            </StackPanel>

            <!-- The waveform and its time ruler -->
            <Grid>
              <Grid.RowDefinitions><RowDefinition Height="*" MinHeight="110"/><RowDefinition Height="22"/></Grid.RowDefinitions>
              <Border Grid.Row="0" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" ClipToBounds="True">
                <Grid x:Name="WaveHost" Background="{Field}" Cursor="IBeam" ToolTip="Drag the marks, or drag across the song to pick a part. Click to move the play line; double-click to play from there.">
                  <Canvas x:Name="WaveCanvas" ClipToBounds="True">
                    <Rectangle x:Name="SelRect" Fill="{Select}" IsHitTestVisible="False" Visibility="Collapsed"/>
                    <Path x:Name="WaveAll" Fill="{WaveOut}" IsHitTestVisible="False"/>
                    <Path x:Name="WaveSel" Fill="{Accent}" IsHitTestVisible="False"/>
                    <Rectangle x:Name="PlayLine" Width="2" Fill="{Ink}" Opacity="0.8" IsHitTestVisible="False" Visibility="Collapsed"/>
                    <Grid x:Name="StartMark" Width="18" IsHitTestVisible="False" Visibility="Collapsed">
                      <Rectangle Width="2" Fill="{Fill}" HorizontalAlignment="Center"/>
                      <Border Width="18" Height="24" CornerRadius="0,0,5,5" Background="{Fill}" VerticalAlignment="Top">
                        <TextBlock Text="S" Foreground="{AccentInk}" FontSize="11" FontWeight="Bold" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                      </Border>
                    </Grid>
                    <Grid x:Name="EndMark" Width="18" IsHitTestVisible="False" Visibility="Collapsed">
                      <Rectangle Width="2" Fill="{Fill}" HorizontalAlignment="Center"/>
                      <Border Width="18" Height="24" CornerRadius="0,0,5,5" Background="{Fill}" VerticalAlignment="Top">
                        <TextBlock Text="E" Foreground="{AccentInk}" FontSize="11" FontWeight="Bold" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                      </Border>
                    </Grid>
                  </Canvas>
                  <TextBlock x:Name="TxtWaveMsg" Text="The song you pick is drawn here, so you can see its loud and quiet parts." Foreground="{Soft}" FontSize="15" HorizontalAlignment="Center" VerticalAlignment="Center" TextWrapping="Wrap" TextAlignment="Center" Margin="30,0" IsHitTestVisible="False"/>
                </Grid>
              </Border>
              <Canvas x:Name="RulerCanvas" Grid.Row="1" ClipToBounds="True" IsHitTestVisible="False"/>
            </Grid>
          </DockPanel>
        </Border>

        <!-- Ringtones made -->
        <Border Grid.Row="2" Style="{StaticResource Card}" Padding="14,12">
          <DockPanel>
            <DockPanel DockPanel.Dock="Top" Margin="2,0,0,8">
              <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
                <Button x:Name="BtnMadeOpen" Content="Open" Style="{StaticResource Small}" ToolTip="Open it in the program Windows uses for it"/>
                <Button x:Name="BtnMadeFolder" Content="Show in folder" Style="{StaticResource Small}" ToolTip="Show it in File Explorer"/>
                <Button x:Name="BtnMadeRemove" Content="Remove from list" Style="{StaticResource Small}" ToolTip="Take it off this list; the file stays where it is"/>
                <Button x:Name="BtnMadeDelete" Content="Move to Recycle Bin" Style="{StaticResource Small}" ToolTip="Move the file to the Recycle Bin (asks first)"/>
                <Button x:Name="BtnOpenOutput" Content="Open ringtones folder" Style="{StaticResource Small}" Margin="0"/>
              </StackPanel>
              <TextBlock Text="Ringtones made" FontSize="16" FontWeight="SemiBold" VerticalAlignment="Center"/>
            </DockPanel>
            <Grid>
              <ListBox x:Name="LstMade" Background="Transparent" BorderThickness="0" ItemContainerStyle="{StaticResource MadeItem}" ScrollViewer.HorizontalScrollBarVisibility="Disabled">
                <ListBox.ContextMenu>
                  <ContextMenu>
                    <MenuItem x:Name="MnuMadePlay" Header="Play"/>
                    <MenuItem x:Name="MnuMadeOpen" Header="Open"/>
                    <MenuItem x:Name="MnuMadeFolder" Header="Show in folder"/>
                    <MenuItem x:Name="MnuMadeSong" Header="Open the song it came from"/>
                    <Separator/>
                    <MenuItem x:Name="MnuMadeRemove" Header="Remove from list (keep the file)"/>
                    <MenuItem x:Name="MnuMadeDelete" Header="Move to Recycle Bin..."/>
                  </ContextMenu>
                </ListBox.ContextMenu>
                <ListBox.ItemTemplate><DataTemplate>
                  <DockPanel>
                    <Button DockPanel.Dock="Left" Uid="Play" Style="{StaticResource Round}" Width="34" Height="34" FontSize="13" Margin="0,0,10,0" Content="{Binding PlayGlyph}" ToolTip="{Binding PlayTip}"/>
                    <Border DockPanel.Dock="Right" Background="{Warn}" CornerRadius="4" Padding="7,2" VerticalAlignment="Center" Visibility="{Binding MissingVisibility}">
                      <TextBlock Text="File missing" Foreground="{Card}" FontSize="11.5" FontWeight="SemiBold"/>
                    </Border>
                    <StackPanel VerticalAlignment="Center" Opacity="{Binding NameOpacity}" ToolTip="{Binding Path}">
                      <TextBlock Text="{Binding Name}" TextTrimming="CharacterEllipsis"/>
                      <TextBlock Text="{Binding Info}" Foreground="{Soft}" FontSize="12" TextTrimming="CharacterEllipsis"/>
                    </StackPanel>
                  </DockPanel>
                </DataTemplate></ListBox.ItemTemplate>
              </ListBox>
              <TextBlock x:Name="TxtNoMade" Text="The ringtones you save are listed here." Foreground="{Soft}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Grid>
          </DockPanel>
        </Border>
      </Grid>
    </Grid>
  </DockPanel>
</Window>
'@


function Set-Status([string]$Text, [string]$Tone = 'Soft') {
    $ui = $script:UI
    if (-not $ui) { return }
    $ui.TxtStatus.Text = $Text
    $ui.TxtStatus.Foreground = Get-Brush $Tone
    $ui.TxtStatus.ToolTip = $Text
}

function Invoke-Safely([scriptblock]$Action) {
    try { & $Action }
    catch {
        Write-AppLog "Error: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)"
        [void](Show-AppMessage "Something went wrong:`n`n$($_.Exception.Message)")
    }
}

function Update-Summary {
    $n = if ($script:SongRows) { $script:SongRows.Count } else { 0 }
    $m = $script:MadeRows.Count
    $parts = @()
    if (Get-MusicFolder) { $parts += ('{0:N0} {1}' -f $n, $(if ($n -eq 1) { 'song' } else { 'songs' })) }
    $parts += ('{0} {1} made' -f $m, $(if ($m -eq 1) { 'ringtone' } else { 'ringtones' }))
    $script:UI.TxtSummary.Text = 'Cut any part of a song into a ringtone  ' + $script:Dot + '  ' + ($parts -join "  $script:Dot  ")
}

#region SONGS
# ---------------------------------------------------------------------------
#  The song list: every MP3, M4A, FLAC and WAV in the music folder. The list
#  from last time (songs.txt) shows at once, then the folder is read again.
# ---------------------------------------------------------------------------
function Start-SongScan {
    param([switch]$Fresh)
    $ui = $script:UI
    $root = Get-MusicFolder
    if ($Fresh) { $script:SongRows = New-Object 'Collections.Generic.List[RingtoneMaker.SongRow]'; Update-SongList }
    if (-not $root) { $ui.PanelNoFolder.Visibility = 'Visible'; $ui.BtnRescan.IsEnabled = $false; Update-SongList; return }
    $ui.PanelNoFolder.Visibility = 'Collapsed'
    $ui.BtnRescan.IsEnabled = $true
    if (-not (Test-Path -LiteralPath $root -PathType Container)) {
        $ui.TxtSongCount.Text = "The music folder ($root) can't be found. Is the drive connected? Settings changes it."
        $ui.TxtSongCount.Foreground = Get-Brush 'Warn'
        return
    }
    if ($script:ScanJob -and -not $script:ScanJob.Done) { return }
    $job = New-Object RingtoneMaker.ScanJob
    $job.Start($root)
    $script:ScanJob = $job
    $ui.BtnRescan.IsEnabled = $false
    if (-not $script:SongRows.Count) { $ui.TxtSongCount.Foreground = Get-Brush 'Soft'; $ui.TxtSongCount.Text = 'Reading your music folder...' }
}

function Read-SongCache {
    <# The song list from last time, if it was for the same folder. #>
    $root = Get-MusicFolder
    if (-not $root -or -not (Test-Path -LiteralPath $script:SongCache)) { return }
    try {
        $lines = [IO.File]::ReadAllLines($script:SongCache, [Text.Encoding]::UTF8)
        if ($lines.Count -lt 1 -or $lines[0] -ne $root) { return }
        $paths = New-Object 'Collections.Generic.List[string]'
        for ($i = 1; $i -lt $lines.Count; $i++) { if ($lines[$i]) { $paths.Add($lines[$i]) } }
        $script:SongRows = [RingtoneMaker.Library]::Rows($paths, $root)
    } catch { Write-AppLog "songs.txt couldn't be read: $($_.Exception.Message)" }
}

function Complete-SongScan {
    $job = $script:ScanJob
    $script:ScanJob = $null
    $ui = $script:UI
    $ui.BtnRescan.IsEnabled = [bool](Get-MusicFolder)
    if ($job.Root -ne (Get-MusicFolder)) { return }   # the folder changed while it was reading
    if ($job.Error) { Set-Status "Couldn't read the music folder: $($job.Error)" 'Bad'; return }
    $script:SongRows = [RingtoneMaker.Library]::Rows($job.Paths, $job.Root)
    try {
        $all = New-Object 'Collections.Generic.List[string]'
        $all.Add($job.Root)
        $all.AddRange($job.Paths)
        [IO.File]::WriteAllLines($script:SongCache, $all, (New-Object Text.UTF8Encoding $false))
    } catch { Write-AppLog "songs.txt couldn't be saved: $($_.Exception.Message)" }
    Update-SongList
    Update-Summary
    Write-AppLog "Music folder read: $($script:SongRows.Count) songs"
}

function Update-SongList {
    $ui = $script:UI
    $q = $ui.TxtSearch.Text
    $rows = [RingtoneMaker.Library]::Filter($script:SongRows, $q)
    $script:SongListLoading = $true
    try {
        $ui.LstSongs.ItemsSource = $rows
        if ($script:Song) {
            foreach ($r in $rows) { if ($r.Path -eq $script:Song.Path) { $ui.LstSongs.SelectedItem = $r; break } }
        }
    } finally { $script:SongListLoading = $false }
    $total = $script:SongRows.Count
    $ui.TxtSongCount.Foreground = Get-Brush 'Soft'
    if (-not (Get-MusicFolder)) { $ui.TxtSongCount.Text = '' }
    elseif ($q.Trim()) { $ui.TxtSongCount.Text = ('{0:N0} of {1:N0} songs match' -f $rows.Count, $total) }
    elseif ($script:ScanJob -and -not $total) { $ui.TxtSongCount.Text = 'Reading your music folder...' }
    else { $ui.TxtSongCount.Text = ('{0:N0} {1} in {2}' -f $total, $(if ($total -eq 1) { 'song' } else { 'songs' }), (Get-MusicFolder)) }
}

function Select-MusicFolder {
    $dlg = New-Object HomeTools.FolderDialog
    $dlg.Description = 'Pick your music folder'
    $dlg.SelectedPath = [Environment]::GetFolderPath('MyMusic')
    if ($dlg.ShowDialog($script:Window) -ne 'OK' -or -not $dlg.SelectedPath) { return }
    $script:Settings.MusicFolder = $dlg.SelectedPath
    Save-AppSetting
    Start-SongScan -Fresh
    Update-Summary
}
#endregion SONGS

#region SONG
# ---------------------------------------------------------------------------
#  The open song: FFmpeg reads it in the background for the waveform, and
#  Windows' own MediaPlayer plays it.
# ---------------------------------------------------------------------------
function Open-Song([string]$Path) {
    $ui = $script:UI
    if (-not $Path) { return }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { Set-Status "That song can't be found any more: $Path" 'Warn'; return }
    Stop-Play
    if ($script:PeakJob) { $script:PeakJob.Cancel(); $script:PeakJob = $null }
    $script:Song = @{ Path = $Path; Title = (Get-CleanTitle $Path); Artist = ''; Album = ''; Seconds = 0.0; Peaks = $null; Ready = $false }
    $script:Sel = @{ Start = 0.0; End = 0.0 }
    $script:PlayHead = 0.0
    $script:Settings.LastSong = $Path
    $ui.TxtSongTitle.Text = $script:Song.Title
    $ui.TxtSongInfo.Text = $Path
    $ui.PanelControls.IsEnabled = $false
    $ui.WaveAll.Data = $null; $ui.WaveSel.Data = $null
    foreach ($el in $ui.SelRect, $ui.StartMark, $ui.EndMark, $ui.PlayLine) { $el.Visibility = 'Collapsed' }
    $ui.RulerCanvas.Children.Clear()
    $ui.TxtPlayPos.Text = ''
    foreach ($b in $ui.TxtStart, $ui.TxtEnd, $ui.TxtLength) { $b.Text = '' }
    $ui.TxtWaveMsg.Visibility = 'Visible'
    $script:MediaReady = $false
    $script:PendingPlay = $null
    try { $script:Player.Open((Get-FileUri $Path)) } catch { Write-AppLog "Player couldn't open $Path : $($_.Exception.Message)" }
    if (-not $script:FFmpeg) {
        $ui.TxtWaveMsg.Text = "FFmpeg is needed to draw the song and make ringtones. Use Install FFmpeg in the bar above."
        Set-Status 'FFmpeg is needed first: see the bar at the top.' 'Warn'
        return
    }
    $ui.TxtWaveMsg.Text = 'Reading the song...'
    $job = New-Object RingtoneMaker.PeakJob
    $job.Start($script:FFmpeg, $Path)
    $script:PeakJob = $job
    Set-Status "Reading $([IO.Path]::GetFileName($Path))..."
}

function Complete-SongLoad {
    $job = $script:PeakJob
    $script:PeakJob = $null
    $ui = $script:UI
    $song = $script:Song
    if (-not $song -or $song.Path -ne $job.File) { return }
    if (-not $job.Peaks -or $job.Peaks.Length -lt 2 -or $job.Seconds -lt 0.2) {
        $why = if ($job.Error) { $job.Error } else { 'there was no sound in it' }
        $ui.TxtWaveMsg.Text = "This song couldn't be read.`n$why"
        Set-Status "FFmpeg couldn't read $([IO.Path]::GetFileName($song.Path)): $why" 'Bad'
        Write-AppLog "Couldn't read $($song.Path): $why"
        return
    }
    $song.Peaks = $job.Peaks
    $song.Seconds = $job.Seconds
    if ($job.Title) { $song.Title = $job.Title }
    $song.Artist = $job.Artist; $song.Album = $job.Album
    $song.Ready = $true
    $ui.TxtSongTitle.Text = $song.Title
    $info = @()
    if ($song.Artist) { $info += $song.Artist }
    if ($song.Album) { $info += $song.Album }
    $info += Format-Clock $song.Seconds
    $info += [IO.Path]::GetFileName($song.Path)
    $ui.TxtSongInfo.Text = $info -join "  $script:Dot  "
    $ui.TxtSongInfo.ToolTip = $song.Path
    $ui.TxtWaveMsg.Visibility = 'Collapsed'
    $ui.PanelControls.IsEnabled = $true
    $end = [Math]::Min(30.0, $song.Seconds)
    $script:Sel = @{ Start = 0.0; End = $end }
    $script:PlayHead = 0.0
    Update-Wave
    Set-Status 'Drag the S and E marks over the part you want, then click Play selection to hear it.'
}

function Get-TimeAt([double]$X) {
    $w = $script:UI.WaveCanvas.ActualWidth
    if ($w -le 0 -or -not $script:Song) { return 0.0 }
    return [Math]::Max(0.0, [Math]::Min($script:Song.Seconds, $X / $w * $script:Song.Seconds))
}

function Get-XAt([double]$Seconds) {
    $w = $script:UI.WaveCanvas.ActualWidth
    if (-not $script:Song -or $script:Song.Seconds -le 0) { return 0.0 }
    return $Seconds / $script:Song.Seconds * $w
}

function Get-Fades {
    <# The fade in and out for the part picked, made to fit inside it. #>
    $len = $script:Sel.End - $script:Sel.Start
    $fi = [Math]::Min([double]$script:UI.SldFadeIn.Value, $len)
    $fo = [Math]::Min([double]$script:UI.SldFadeOut.Value, $len)
    return @{ In = $fi; Out = $fo; Length = $len }
}

function Update-Wave {
    <# Draws the whole song again (a new song, or the window changed size). #>
    $ui = $script:UI
    $song = $script:Song
    if (-not $song -or -not $song.Ready) { return }
    $w = $ui.WaveCanvas.ActualWidth; $h = $ui.WaveCanvas.ActualHeight
    if ($w -lt 4 -or $h -lt 4) { return }
    $ui.WaveAll.Data = [RingtoneMaker.Wave]::Build($song.Peaks, $song.Seconds, $w, $h, 0, $song.Seconds, 0, 0)
    foreach ($m in $ui.StartMark, $ui.EndMark) { $m.Height = $h; $m.Visibility = 'Visible' }
    $ui.SelRect.Height = $h; $ui.SelRect.Visibility = 'Visible'
    $ui.PlayLine.Height = $h; $ui.PlayLine.Visibility = 'Visible'
    # The time ruler: a tick every so many seconds, far enough apart to read.
    $ui.RulerCanvas.Children.Clear()
    $pps = $w / $song.Seconds
    $step = 600
    foreach ($s in 1, 2, 5, 10, 15, 30, 60, 120, 300) { if ($s * $pps -ge 64) { $step = $s; break } }
    $soft = Get-Brush 'Soft'
    for ($t = 0; $t -le $song.Seconds; $t += $step) {
        $x = $t * $pps
        $tick = New-Object Windows.Shapes.Rectangle
        $tick.Width = 1; $tick.Height = 5; $tick.Fill = $soft
        [Windows.Controls.Canvas]::SetLeft($tick, $x); [Windows.Controls.Canvas]::SetTop($tick, 0)
        [void]$ui.RulerCanvas.Children.Add($tick)
        if ($x -lt $w - 30) {
            $tb = New-Object Windows.Controls.TextBlock
            $tb.Text = Format-Clock $t; $tb.FontSize = 11; $tb.Foreground = $soft
            [Windows.Controls.Canvas]::SetLeft($tb, $x + 3); [Windows.Controls.Canvas]::SetTop($tb, 3)
            [void]$ui.RulerCanvas.Children.Add($tb)
        }
    }
    Update-Marks
    Update-PlayLine
}

function Update-Marks {
    <# The picked part: its shading, the coloured waveform with the fades, the marks and the boxes. #>
    param([switch]$KeepBoxes)
    $ui = $script:UI
    $song = $script:Song
    if (-not $song -or -not $song.Ready) { return }
    $w = $ui.WaveCanvas.ActualWidth; $h = $ui.WaveCanvas.ActualHeight
    $s = $script:Sel.Start; $e = $script:Sel.End
    $xs = Get-XAt $s; $xe = Get-XAt $e
    [Windows.Controls.Canvas]::SetLeft($ui.SelRect, $xs)
    $ui.SelRect.Width = [Math]::Max(1, $xe - $xs)
    [Windows.Controls.Canvas]::SetLeft($ui.StartMark, $xs - 9)
    [Windows.Controls.Canvas]::SetLeft($ui.EndMark, $xe - 9)
    $f = Get-Fades
    if ($w -ge 4 -and $h -ge 4) { $ui.WaveSel.Data = [RingtoneMaker.Wave]::Build($song.Peaks, $song.Seconds, $w, $h, $s, $e, $f.In, $f.Out) }
    if (-not $KeepBoxes) {
        $ui.TxtStart.Text = Format-Time $s
        $ui.TxtEnd.Text = Format-Time $e
        $ui.TxtLength.Text = Format-Time ($e - $s)
    }
    Update-KindInfo
}

function Update-PlayLine {
    $ui = $script:UI
    if (-not $script:Song -or -not $script:Song.Ready) { return }
    [Windows.Controls.Canvas]::SetLeft($ui.PlayLine, (Get-XAt $script:PlayHead) - 1)
    $ui.TxtPlayPos.Text = if ($script:Playing) { "Playing  $(Format-Time $script:PlayHead)" } else { "Play line  $(Format-Time $script:PlayHead)" }
}

function Set-Selection {
    <# Puts the marks at Start and End, kept inside the song and at least half a second apart.
       Moving says which mark is being moved, so the other one stays put. #>
    param([double]$Start, [double]$End, [string]$Moving = '')
    $song = $script:Song
    if (-not $song -or -not $song.Ready) { return }
    $d = $song.Seconds
    $min = [Math]::Min($script:MinLength, $d)
    $Start = [Math]::Max(0.0, [Math]::Min($Start, $d))
    $End = [Math]::Max(0.0, [Math]::Min($End, $d))
    if ($End - $Start -lt $min) {
        if ($Moving -eq 'End') { $End = [Math]::Min($d, $Start + $min); $Start = [Math]::Min($Start, $End - $min) }
        else { $Start = [Math]::Max(0.0, $End - $min); $End = [Math]::Max($End, $Start + $min) }
    }
    $script:Sel = @{ Start = [Math]::Round($Start, 2); End = [Math]::Round($End, 2) }
    Update-Marks
}

function Set-MarkFromBox([string]$Which) {
    $ui = $script:UI
    if (-not $script:Song -or -not $script:Song.Ready) { return }
    $box = switch ($Which) { 'Start' { $ui.TxtStart } 'End' { $ui.TxtEnd } default { $ui.TxtLength } }
    $v = ConvertFrom-TimeText $box.Text
    if ($null -eq $v) {
        Set-Status "That isn't a time. Type it as minutes and seconds, such as 1:23.4, or just seconds, such as 83.4." 'Warn'
        Update-Marks
        return
    }
    switch ($Which) {
        'Start' {
            # Typed past the end mark: the part moves along, keeping its length.
            $len = $script:Sel.End - $script:Sel.Start
            if ($v -gt $script:Sel.End - $script:MinLength) { Set-Selection $v ($v + $len) 'Start' } else { Set-Selection $v $script:Sel.End 'Start' }
        }
        'End' { Set-Selection $script:Sel.Start $v 'End' }
        default { Set-Selection $script:Sel.Start ($script:Sel.Start + $v) 'End' }
    }
}

function Move-Mark([string]$Which, [double]$By) {
    if (-not $script:Song -or -not $script:Song.Ready) { return }
    if ($Which -eq 'Start') { Set-Selection ($script:Sel.Start + $By) $script:Sel.End 'Start' }
    else { Set-Selection $script:Sel.Start ($script:Sel.End + $By) 'End' }
}

function Set-MarkAtPlayLine([string]$Which) {
    if (-not $script:Song -or -not $script:Song.Ready) { return }
    $t = $script:PlayHead
    if ($Which -eq 'Start') {
        $end = if ($script:Sel.End -gt $t + $script:MinLength) { $script:Sel.End } else { [Math]::Min($script:Song.Seconds, $t + 30) }
        Set-Selection $t $end 'Start'
        Set-Status "Start mark put at $(Format-Time $script:Sel.Start)."
    } else {
        if ($t -le $script:Sel.Start + 0.05) { Set-Status 'The end mark has to come after the start mark. Move the play line further on first.' 'Warn'; return }
        Set-Selection $script:Sel.Start $t 'End'
        Set-Status "End mark put at $(Format-Time $script:Sel.End)."
    }
}

function Update-KindInfo {
    $ui = $script:UI
    $len = if ($script:Song -and $script:Song.Ready) { $script:Sel.End - $script:Sel.Start } else { 0 }
    if ($ui.RbIphone.IsChecked) {
        if ($len -gt $script:IphoneMax + 0.05) {
            $ui.TxtKindInfo.Foreground = Get-Brush 'Warn'
            $ui.TxtKindInfo.Text = "iPhones only use ringtones up to 40 seconds, and this part is $(Format-Time $len). Make it shorter, or Save offers to cut it to 40 seconds."
        } else {
            $ui.TxtKindInfo.Foreground = Get-Brush 'Soft'
            $ui.TxtKindInfo.Text = 'An iPhone ringtone (.m4r) can be up to 40 seconds long.'
        }
    } else {
        $ui.TxtKindInfo.Foreground = Get-Brush 'Soft'
        $ui.TxtKindInfo.Text = 'An Android ringtone (.mp3) can be any length; 30 seconds or less suits most phones.'
    }
}
#endregion SONG

#region PLAY
# ---------------------------------------------------------------------------
#  Listening: Play selection stops at the end mark and plays the fades by
#  turning the volume up and down; Play from start mark plays on.
# ---------------------------------------------------------------------------
$script:Player = New-Object Windows.Media.MediaPlayer
$script:MadePlayer = New-Object Windows.Media.MediaPlayer
$script:BaseVolume = 0.8

function Get-PlayVolume([double]$At) {
    if ($script:PlayMode -ne 'Selection') { return $script:BaseVolume }
    $f = Get-Fades
    $s = $script:Sel.Start; $e = $script:Sel.End
    $v = 1.0
    if ($f.In -gt 0 -and $At -lt $s + $f.In) { $v = [Math]::Max(0.0, ($At - $s) / $f.In) }
    if ($f.Out -gt 0 -and $At -gt $e - $f.Out) { $v = [Math]::Min($v, [Math]::Max(0.0, ($e - $At) / $f.Out)) }
    return $script:BaseVolume * $v
}

function Start-Play([double]$From, [string]$Mode) {
    if (-not $script:Song -or -not $script:Song.Ready) { return }
    Stop-MadePlay
    $script:PlayMode = $Mode
    if (-not $script:MediaReady) { $script:PendingPlay = @{ From = $From; Mode = $Mode }; Set-Status 'Getting the song ready to play...'; return }
    $script:PlayHead = $From
    $script:Player.Position = [TimeSpan]::FromSeconds($From)
    $script:Player.Volume = Get-PlayVolume $From
    $script:Player.Play()
    $script:Playing = $true
    $script:PlayStarted = Get-Date
    Update-PlayButton
    Update-PlayLine
}

function Stop-Play {
    param([switch]$BackToStart)
    if ($script:Playing) {
        try { $script:Player.Pause() } catch { Write-Verbose 'pause' }
        if ($BackToStart) { $script:PlayHead = $script:Sel.Start }
        else { $script:PlayHead = [Math]::Min($script:Song.Seconds, $script:Player.Position.TotalSeconds) }
    }
    $script:Playing = $false
    $script:PendingPlay = $null
    Update-PlayButton
    Update-PlayLine
}

function Switch-Play {
    if ($script:Playing) { Stop-Play } else { Start-Play $script:Sel.Start 'Selection' }
}

function Update-PlayButton {
    $ui = $script:UI
    $ui.TxtPlaySelGlyph.Text = if ($script:Playing -and $script:PlayMode -eq 'Selection') { [string][char]0xE71A } else { [string][char]0xE768 }
}

function Invoke-Tick {
    # Playing: move the play line, play the fades, stop at the end mark.
    if ($script:Playing) {
        $pos = $script:Player.Position.TotalSeconds
        # Just after Play the position can still read the old place for a moment.
        if (((Get-Date) - $script:PlayStarted).TotalMilliseconds -lt 150 -and [Math]::Abs($pos - $script:PlayHead) -gt 1) { $pos = $script:PlayHead }
        $script:PlayHead = $pos
        if ($script:PlayMode -eq 'Selection') {
            if ($pos -ge $script:Sel.End - 0.02) { Stop-Play -BackToStart; return }
            $script:Player.Volume = Get-PlayVolume $pos
        }
        Update-PlayLine
    }
    # Background jobs.
    if ($script:PeakJob -and $script:PeakJob.Done) { Invoke-Safely { Complete-SongLoad } }
    if ($script:ScanJob -and $script:ScanJob.Done) { Invoke-Safely { Complete-SongScan } }
    if ($script:SaveJob -and $script:SaveJob.Done) { Invoke-Safely { Complete-Save } }
}
#endregion PLAY

#region SAVE
# ---------------------------------------------------------------------------
#  Saving: FFmpeg cuts the part, adds the fades (and evens out the volume if
#  asked), and writes an iPhone .m4r (AAC) or an Android .mp3. It writes to a
#  .part file first and renames it when it's finished, so a half-made file is
#  never left with the ringtone's name.
# ---------------------------------------------------------------------------
function Get-FfmpegArgs {
    param([string]$Source, [string]$Target, [double]$Start, [double]$Length, [double]$FadeIn, [double]$FadeOut, [bool]$Louder, [string]$Kind, [string]$Title)
    $n = { param([double]$v) $v.ToString('0.###', $script:Inv) }
    $filters = @()
    if ($Louder) { $filters += 'loudnorm=I=-14:TP=-1.5:LRA=11' }
    if ($FadeIn -gt 0) { $filters += "afade=t=in:st=0:d=$(& $n $FadeIn)" }
    if ($FadeOut -gt 0) { $filters += "afade=t=out:st=$(& $n ([Math]::Max(0, $Length - $FadeOut))):d=$(& $n $FadeOut)" }
    if (-not $filters) { $filters = @('anull') }
    $codec = if ($Kind -eq 'iPhone') { '-c:a aac -b:a 256k -f ipod' } else { '-c:a libmp3lame -b:a 192k -id3v2_version 3 -f mp3' }
    $t = $Title.Replace('"', "'")
    return ('-hide_banner -nostdin -y -ss {0} -t {1} -i "{2}" -map 0:a:0 -vn -map_metadata -1 -metadata title="{3}" -af "{4}" -ar 44100 -ac 2 {5} "{6}"' -f
        (& $n $Start), (& $n $Length), $Source, $t, ($filters -join ','), $codec, $Target)
}

function Save-Ringtone {
    param([string]$Target)   # given only by tests, which can't answer the Save box
    $ui = $script:UI
    $song = $script:Song
    if (-not $song -or -not $song.Ready) { return }
    if (-not $script:FFmpeg) { Install-FFmpeg; return }
    if ($script:SaveJob) { Set-Status 'Still making the last ringtone...' 'Warn'; return }
    Stop-Play
    $kind = if ($ui.RbAndroid.IsChecked) { 'Android' } else { 'iPhone' }
    $len = $script:Sel.End - $script:Sel.Start
    if ($kind -eq 'iPhone' -and $len -gt $script:IphoneMax + 0.05) {
        $ok = Show-AppMessage ("iPhones only use ringtones up to 40 seconds long, and the part you picked is $(Format-Time $len).`n`n" +
            "Make it 40 seconds, from the start mark at $(Format-Time $script:Sel.Start)? (Or click Cancel and move the marks yourself.)") -Title 'Too long for an iPhone' -YesText 'Make it 40 seconds' -NoText 'Cancel'
        if (-not $ok) { return }
        Set-Selection $script:Sel.Start ($script:Sel.Start + $script:IphoneMax) 'End'
    }
    $ext = if ($kind -eq 'iPhone') { '.m4r' } else { '.mp3' }
    $folder = Get-OutputFolder
    if (-not (Test-Path -LiteralPath $folder -PathType Container)) {
        try { New-Item -ItemType Directory -Path $folder -Force | Out-Null }
        catch { Write-AppLog "Couldn't make $folder : $($_.Exception.Message)"; $folder = [Environment]::GetFolderPath('MyDocuments') }
    }
    $dlg = New-Object Microsoft.Win32.SaveFileDialog
    $dlg.Title = 'Save ringtone'
    $dlg.InitialDirectory = $folder
    $dlg.FileName = (Get-SafeName $song.Title) + $ext
    $dlg.DefaultExt = $ext
    $dlg.AddExtension = $true
    $dlg.OverwritePrompt = $true
    $dlg.Filter = if ($kind -eq 'iPhone') { 'iPhone ringtone (*.m4r)|*.m4r' } else { 'MP3 ringtone (*.mp3)|*.mp3' }
    if ($Target) { $target = $Target }
    elseif ($dlg.ShowDialog($script:Window)) { $target = $dlg.FileName }
    else { return }
    if ([IO.Path]::GetExtension($target) -ne $ext) { $target += $ext }
    if ([IO.Path]::GetFullPath($target) -eq [IO.Path]::GetFullPath($song.Path)) {
        [void](Show-AppMessage "That's the song itself. Pick another name, so the song isn't replaced by the ringtone." -Title 'Pick another name')
        return
    }
    $f = Get-Fades
    $title = [IO.Path]::GetFileNameWithoutExtension($target)
    $part = "$target.part"
    $cmd = Get-FfmpegArgs -Source $song.Path -Target $part -Start $script:Sel.Start -Length $f.Length -FadeIn $f.In -FadeOut $f.Out -Louder ([bool]$ui.ChkLouder.IsChecked) -Kind $kind -Title $title
    Write-AppLog "Making $target : ffmpeg $cmd"
    $job = New-Object RingtoneMaker.ProcJob
    $job.Tag = @{ Target = $target; Part = $part; Kind = $kind; Start = $script:Sel.Start; End = $script:Sel.End; Song = $song.Title; SongPath = $song.Path; FadeIn = $f.In; FadeOut = $f.Out; Louder = [bool]$ui.ChkLouder.IsChecked }
    $job.Start($script:FFmpeg, $cmd)
    $script:SaveJob = $job
    $ui.BtnSave.IsEnabled = $false
    Set-Status "Making $([IO.Path]::GetFileName($target))..."
}

function Complete-Save {
    $job = $script:SaveJob
    $script:SaveJob = $null
    $ui = $script:UI
    $ui.BtnSave.IsEnabled = $true
    $t = $job.Tag
    if ($job.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $t.Part)) {
        Remove-Item -LiteralPath $t.Part -Force -ErrorAction SilentlyContinue
        Write-AppLog "FFmpeg failed ($($job.ExitCode)) for $($t.Target): $($job.Error)"
        Set-Status "The ringtone couldn't be made." 'Bad'
        [void](Show-AppMessage "FFmpeg couldn't make the ringtone.`n`nWhat it said:`n$($job.Error)" -Title "Couldn't make it")
        return
    }
    # A ringtone with the same name, listed or playing, is replaced.
    $old = $script:MadeRows | Where-Object { $_.Path -eq $t.Target } | Select-Object -First 1
    if ($old -and $old.Playing) { Stop-MadePlay }
    try { Move-Item -LiteralPath $t.Part -Destination $t.Target -Force }
    catch {
        Write-AppLog "Couldn't rename $($t.Part): $($_.Exception.Message)"
        [void](Show-AppMessage "The ringtone was made but couldn't be given its name (is a file with that name open in another program?).`n`nIt's saved as $($t.Part)." -Title 'Nearly done')
        return
    }
    $rec = [ordered]@{ Path = $t.Target; Kind = $t.Kind; Song = $t.Song; SongPath = $t.SongPath; Start = $t.Start; End = $t.End; Made = (Get-Date).ToString('s') }
    if ($old) { [void]$script:MadeRows.Remove($old) }
    $row = New-MadeRow $rec
    $script:MadeRows.Insert(0, $row)
    Save-Made
    $script:UI.LstMade.SelectedItem = $row
    $script:UI.LstMade.ScrollIntoView($row)
    Update-MadeEmpty
    Update-Summary
    Write-AppLog "Saved $($t.Target)"
    Set-Status "Saved $([IO.Path]::GetFileName($t.Target)) in $([IO.Path]::GetDirectoryName($t.Target))." 'Good'
}
#endregion SAVE

#region MADE
# ---------------------------------------------------------------------------
#  Ringtones made: ringtones.json in the data folder, newest first.
# ---------------------------------------------------------------------------
$script:MadeRows = New-Object Collections.ObjectModel.ObservableCollection[object]

function New-MadeRow($Rec) {
    $r = New-Object RingtoneMaker.MadeRow
    $r.Data = $Rec
    $r.Path = [string]$Rec.Path
    $r.Name = [IO.Path]::GetFileName($r.Path)
    $r.Kind = [string]$Rec.Kind
    Update-MadeRow $r
    return $r
}

function Update-MadeRow($Row) {
    $rec = $Row.Data
    $bits = @()
    $bits += $(if ($rec.Kind -eq 'iPhone') { 'iPhone' } else { 'Android' })
    try { $bits += Format-Time ([double]$rec.End - [double]$rec.Start) } catch { Write-Verbose 'no length' }
    try { $bits += ([datetime]::Parse([string]$rec.Made, $script:Inv)).ToString('d MMM yyyy HH:mm') } catch { Write-Verbose 'no date' }
    if ($rec.Song) { $bits += "from $($rec.Song)" }
    $Row.Info = $bits -join "  $script:Dot  "
    $Row.Missing = -not (Test-Path -LiteralPath $Row.Path -PathType Leaf)
}

function Import-Made {
    if (-not (Test-Path -LiteralPath $script:MadePath)) { return }
    try {
        $list = @(Get-Content -LiteralPath $script:MadePath -Raw -Encoding UTF8 | ConvertFrom-Json)
        foreach ($m in $list) {
            if (-not $m -or -not $m.Path) { continue }
            $rec = [ordered]@{}
            foreach ($p in $m.PSObject.Properties) { $rec[$p.Name] = $p.Value }
            $script:MadeRows.Add((New-MadeRow $rec))
        }
    } catch { Write-AppLog "ringtones.json couldn't be read: $($_.Exception.Message)" }
}

function Save-Made {
    try {
        $list = @($script:MadeRows | ForEach-Object { [pscustomobject]$_.Data })
        ConvertTo-Json -InputObject $list -Depth 4 | Set-Content -LiteralPath $script:MadePath -Encoding UTF8
    } catch { Write-AppLog "ringtones.json couldn't be saved: $($_.Exception.Message)" }
}

function Update-MadeEmpty {
    $script:UI.TxtNoMade.Visibility = if ($script:MadeRows.Count) { 'Collapsed' } else { 'Visible' }
    $has = [bool]$script:UI.LstMade.SelectedItem
    foreach ($b in $script:UI.BtnMadeOpen, $script:UI.BtnMadeFolder, $script:UI.BtnMadeRemove, $script:UI.BtnMadeDelete) { $b.IsEnabled = $has }
}

function Start-MadePlay($Row) {
    if (-not $Row) { return }
    if ($Row.Playing) { Stop-MadePlay; return }
    Update-MadeRow $Row
    if ($Row.Missing) { Set-Status "$($Row.Name) isn't there any more." 'Warn'; return }
    Stop-Play
    Stop-MadePlay
    $script:MadePlaying = $Row
    $play = $Row.Path
    if ([IO.Path]::GetExtension($play) -eq '.m4r') {
        # Windows' player doesn't know the .m4r name (it's an ordinary .m4a inside), so it plays a copy named .m4a.
        $dir = $script:PlayTemp
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $copy = Join-Path $dir ('ringtone-{0}.m4a' -f [guid]::NewGuid().ToString('N').Substring(0, 8))
        Clear-PlayTemp
        $script:MadePlayer.Close()
        Copy-Item -LiteralPath $play -Destination $copy -Force
        $play = $copy
    }
    $script:MadePlayer.Open((Get-FileUri $play))
    $script:MadePlayer.Volume = $script:BaseVolume
    $script:MadePlayer.Play()
    $Row.Playing = $true
    Set-Status "Playing $($Row.Name)."
}

function Stop-MadePlay {
    if ($script:MadePlaying) {
        try { $script:MadePlayer.Stop(); $script:MadePlayer.Close() } catch { Write-Verbose 'stop' }
        $script:MadePlaying.Playing = $false
        $script:MadePlaying = $null
    }
}

function Get-PickedMade { return $script:UI.LstMade.SelectedItem }

$script:PlayTemp = Join-Path ([IO.Path]::GetTempPath()) $script:AppName
function Clear-PlayTemp {
    <# Removes the .m4a copies made to play .m4r ringtones (they're only copies; the ringtones aren't touched). #>
    if (-not (Test-Path -LiteralPath $script:PlayTemp)) { return }
    Get-ChildItem -LiteralPath $script:PlayTemp -Filter 'ringtone-*.m4a' -File -ErrorAction SilentlyContinue | ForEach-Object {
        try { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction Stop } catch { Write-Verbose 'still in use' }
    }
}

function Open-Made($Row) {
    if (-not $Row) { return }
    Update-MadeRow $Row
    if ($Row.Missing) { Set-Status "$($Row.Name) isn't there any more." 'Warn'; return }
    $ext = [IO.Path]::GetExtension($Row.Path)
    if (-not [RingtoneMaker.Assoc]::Program($ext)) {
        # No program is set for this kind of file (usual for .m4r, which is meant for iPhones).
        $what = if ($ext -eq '.m4r') { "$ext files are iPhone ringtones, and Windows has no program set to open them" } else { "Windows has no program set to open $ext files" }
        $here = Show-AppMessage "$what.`n`nPlay it here instead? (Or click Show in folder to see the file, ready to copy to your phone.)" -Title 'Open' -YesText 'Play it here' -NoText 'Show in folder'
        if ($here) { Start-MadePlay $Row } else { Show-MadeInFolder $Row }
        return
    }
    try { Start-Process -FilePath $Row.Path }
    catch {
        Write-AppLog "Couldn't open $($Row.Path): $($_.Exception.Message)"
        if (Show-AppMessage "Windows couldn't open $($Row.Name).`n`n$($_.Exception.Message)`n`nPlay it here instead?" -Title 'Open' -YesText 'Play it here' -NoText 'Cancel') { Start-MadePlay $Row }
    }
}

function Show-MadeInFolder($Row) {
    if (-not $Row) { return }
    if (Test-Path -LiteralPath $Row.Path -PathType Leaf) { Start-Process -FilePath 'explorer.exe' -ArgumentList "/select,`"$($Row.Path)`"" }
    else {
        $dir = [IO.Path]::GetDirectoryName($Row.Path)
        if (Test-Path -LiteralPath $dir -PathType Container) { Start-Process -FilePath 'explorer.exe' -ArgumentList "`"$dir`"" }
        Set-Status "$($Row.Name) isn't there any more." 'Warn'
    }
}

function Remove-MadeFromList($Row) {
    if (-not $Row) { return }
    if ($Row.Playing) { Stop-MadePlay }
    [void]$script:MadeRows.Remove($Row)
    Save-Made; Update-MadeEmpty; Update-Summary
    Set-Status "Took $($Row.Name) off the list. The file is still in $([IO.Path]::GetDirectoryName($Row.Path))."
}

function Remove-MadeFile($Row) {
    if (-not $Row) { return }
    Update-MadeRow $Row
    if ($Row.Missing) {
        if (Show-AppMessage "$($Row.Name) isn't there any more. Take it off the list?" -Title 'File missing' -YesText 'Take it off' -NoText 'Cancel') { Remove-MadeFromList $Row }
        return
    }
    if (-not (Show-AppMessage "Move $($Row.Name) to the Recycle Bin?`n`nYou can Restore it from the Recycle Bin if you change your mind. It's taken off this list too." -Title 'Move to the Recycle Bin' -YesText 'Move it' -NoText 'Cancel')) { return }
    if ($Row.Playing) { Stop-MadePlay }
    try { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($Row.Path, 'OnlyErrorDialogs', 'SendToRecycleBin') }
    catch { Set-Status "Couldn't move it to the Recycle Bin: $($_.Exception.Message)" 'Bad'; return }
    Write-AppLog "Moved to the Recycle Bin: $($Row.Path)"
    [void]$script:MadeRows.Remove($Row)
    Save-Made; Update-MadeEmpty; Update-Summary
    Set-Status "Moved $($Row.Name) to the Recycle Bin." 'Good'
}

function Get-RowFromSource($Source) {
    $o = $Source
    while ($o -and -not ($o -is [Windows.Controls.ListBoxItem])) {
        $o = if ($o -is [Windows.Media.Visual] -or $o -is [Windows.Media.Media3D.Visual3D]) { [Windows.Media.VisualTreeHelper]::GetParent($o) } else { $o.Parent }
    }
    return $o
}
#endregion MADE

function Open-SongFile {
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Title = 'Open a song'
    $dlg.Filter = 'Songs (*.mp3, *.m4a, *.flac, *.wav)|*.mp3;*.m4a;*.flac;*.wav|All files (*.*)|*.*'
    $music = Get-MusicFolder
    $dlg.InitialDirectory = if ($music -and (Test-Path -LiteralPath $music)) { $music } else { [Environment]::GetFolderPath('MyMusic') }
    if ($dlg.ShowDialog($script:Window)) {
        $script:UI.LstSongs.SelectedItem = $null
        Open-Song $dlg.FileName
    }
}
#endregion SCREEN


# ---------------------------------------------------------------------------
#  Start
# ---------------------------------------------------------------------------
try {
    $window = New-XamlWindow $mainXaml
    $script:Window = $window
    $window.Title = "$script:AppName v$script:AppVersion"   # name and version, so the title bar always shows which build is running
    $area = [Windows.SystemParameters]::WorkArea
    $window.MinWidth  = [Math]::Min($window.MinWidth, $area.Width)    # small screens: the window may get smaller than usual
    $window.MinHeight = [Math]::Min($window.MinHeight, $area.Height)
    $window.Width  = [Math]::Min($area.Width, 1620)
    $window.Height = [Math]::Min($area.Height, 1080)
    $saved = @("$($script:Settings.Window)" -split ',' | Where-Object { $_ -ne '' })
    if ($saved.Count -ge 4) {
        $l = [double]$saved[0]; $tp = [double]$saved[1]; $wd = [double]$saved[2]; $ht = [double]$saved[3]
        $vs = [Windows.SystemParameters]::VirtualScreenWidth; $vh = [Windows.SystemParameters]::VirtualScreenHeight
        $vl = [Windows.SystemParameters]::VirtualScreenLeft; $vt = [Windows.SystemParameters]::VirtualScreenTop
        if ($wd -ge $window.MinWidth -and $ht -ge $window.MinHeight -and $l -ge $vl - 50 -and $tp -ge $vt - 50 -and $l + 200 -le $vl + $vs -and $tp + 100 -le $vt + $vh) {
            # A size saved before the window got bigger grows once to the new size, centred where it was.
            if ([int]$script:Settings.SizeVersion -lt 2 -and ($wd -lt $window.Width -or $ht -lt $window.Height)) {
                $l = [Math]::Max($area.Left, $l - ($window.Width - $wd) / 2); $tp = [Math]::Max($area.Top, $tp - ($window.Height - $ht) / 2)
                $wd = [Math]::Max($wd, $window.Width); $ht = [Math]::Max($ht, $window.Height)
                if ($l + $wd -gt $area.Right) { $l = [Math]::Max($area.Left, $area.Right - $wd) }
                if ($tp + $ht -gt $area.Bottom) { $tp = [Math]::Max($area.Top, $area.Bottom - $ht) }
            }
            # Never wider or taller than the screens, and never hanging off the right or bottom.
            $wd = [Math]::Min($wd, $vs); $ht = [Math]::Min($ht, $vh)
            if ($l + $wd -gt $vl + $vs) { $l = $vl + $vs - $wd }
            if ($tp + $ht -gt $vt + $vh) { $tp = $vt + $vh - $ht }
            $window.WindowStartupLocation = 'Manual'; $window.Left = $l; $window.Top = $tp; $window.Width = $wd; $window.Height = $ht
            if ($saved.Count -ge 5 -and $saved[4] -eq '1') { $window.WindowState = 'Maximized' }
        }
    }
    $script:Settings.SizeVersion = 2
    if ($script:AppIcon) { $window.Icon = $script:AppIcon }
    $ui = @{}
    foreach ($n in 'ImgLogo', 'TxtSummary', 'BtnOpen', 'BtnSettings', 'BtnHelp', 'BtnAbout', 'TxtStatus',
                   'BtnRescan', 'BtnClearSearch', 'TxtSearch', 'TxtSearchHint', 'TxtSongCount', 'LstSongs', 'PanelNoFolder', 'BtnChooseMusic',
                   'PanelFfmpeg', 'BtnInstallFfmpeg', 'BtnFfmpegAgain', 'TxtSongTitle', 'TxtSongInfo',
                   'PanelControls', 'TxtPlayPos', 'BtnPlaySel', 'TxtPlaySelGlyph', 'BtnPlayStart', 'BtnStop',
                   'BtnStartBack', 'TxtStart', 'BtnStartFwd', 'BtnSetStart', 'BtnEndBack', 'TxtEnd', 'BtnEndFwd', 'BtnSetEnd', 'TxtLength',
                   'SldFadeIn', 'TxtFadeIn', 'SldFadeOut', 'TxtFadeOut', 'ChkLouder', 'BtnSave', 'RbIphone', 'RbAndroid', 'TxtKindInfo',
                   'WaveHost', 'WaveCanvas', 'SelRect', 'WaveAll', 'WaveSel', 'PlayLine', 'StartMark', 'EndMark', 'TxtWaveMsg', 'RulerCanvas',
                   'BtnMadeOpen', 'BtnMadeFolder', 'BtnMadeRemove', 'BtnMadeDelete', 'BtnOpenOutput', 'LstMade', 'TxtNoMade',
                   'MnuMadePlay', 'MnuMadeOpen', 'MnuMadeFolder', 'MnuMadeSong', 'MnuMadeRemove', 'MnuMadeDelete') { $ui[$n] = $window.FindName($n) }
    $script:UI = $ui
    $ui.ImgLogo.Source = Get-AssetImage 'Ringtone-Maker.png'
    $ui.PanelFfmpeg.Visibility = if ($script:FFmpeg) { 'Collapsed' } else { 'Visible' }

    # What's kept between runs.
    $script:Song = $null
    $script:Sel = @{ Start = 0.0; End = 0.0 }
    $script:PlayHead = 0.0
    $script:Playing = $false
    $script:SongRows = New-Object 'Collections.Generic.List[RingtoneMaker.SongRow]'
    Read-SongCache
    Import-Made
    $ui.LstMade.ItemsSource = $script:MadeRows
    $script:Loading = $true
    $ui.SldFadeIn.Value = [double]$script:Settings.FadeIn
    $ui.SldFadeOut.Value = [double]$script:Settings.FadeOut
    $ui.TxtFadeIn.Text = '{0} s' -f $ui.SldFadeIn.Value.ToString('0.0', $script:Inv)
    $ui.TxtFadeOut.Text = '{0} s' -f $ui.SldFadeOut.Value.ToString('0.0', $script:Inv)
    $ui.ChkLouder.IsChecked = [bool]$script:Settings.Louder
    if ($script:Settings.Kind -eq 'Android') { $ui.RbAndroid.IsChecked = $true } else { $ui.RbIphone.IsChecked = $true }
    $script:Loading = $false
    Update-KindInfo

    # The players' own events.
    $script:Player.Add_MediaOpened({
            $script:MediaReady = $true
            if ($script:PendingPlay) { $p = $script:PendingPlay; $script:PendingPlay = $null; Invoke-Safely { Start-Play $p.From $p.Mode } }
        })
    $script:Player.Add_MediaFailed({
            param($s, $e)
            $script:MediaReady = $false; $script:Playing = $false
            Write-AppLog "Windows couldn't play $($script:Song.Path): $($e.ErrorException.Message)"
            Set-Status "Windows can't play this song here, so you can't listen to it first ($($e.ErrorException.Message)). You can still save a ringtone from it." 'Warn'
            Update-PlayButton
        })
    $script:Player.Add_MediaEnded({ Invoke-Safely { Stop-Play; $script:PlayHead = $script:Song.Seconds; Update-PlayLine } })
    $script:MadePlayer.Add_MediaEnded({ Stop-MadePlay })
    $script:MadePlayer.Add_MediaFailed({ param($s, $e) $n = if ($script:MadePlaying) { $script:MadePlaying.Name } else { 'it' }; Stop-MadePlay; Set-Status "Windows couldn't play $n here: $($e.ErrorException.Message)" 'Warn' })

    # Top and bottom buttons.
    $ui.BtnOpen.Add_Click({ Invoke-Safely { Open-SongFile } })
    $ui.BtnSettings.Add_Click({ Invoke-Safely { Show-Settings; Update-Summary; Update-SongList } })
    $ui.BtnHelp.Add_Click({ Show-Help })
    $ui.BtnAbout.Add_Click({ Show-About -Owner $window })
    $ui.BtnInstallFfmpeg.Add_Click({ Invoke-Safely { Install-FFmpeg } })
    $ui.BtnFfmpegAgain.Add_Click({ Invoke-Safely { [void](Update-FFmpeg) } })

    # Songs: search, the list, Rescan, Choose music folder.
    $ui.TxtSearch.Add_TextChanged({
            $ui.BtnClearSearch.IsEnabled = [bool]$ui.TxtSearch.Text
            $ui.TxtSearchHint.Visibility = if ($ui.TxtSearch.Text) { 'Collapsed' } else { 'Visible' }
            Invoke-Safely { Update-SongList }
        })
    $ui.TxtSearch.Add_PreviewKeyDown({ param($s, $e) if ($e.Key -eq 'Escape' -and $ui.TxtSearch.Text) { $e.Handled = $true; $ui.TxtSearch.Clear() } })
    $ui.BtnClearSearch.Add_Click({ $ui.TxtSearch.Clear(); [void]$ui.TxtSearch.Focus() })
    $ui.LstSongs.Add_SelectionChanged({
            if ($script:SongListLoading -or -not $ui.LstSongs.SelectedItem) { return }
            $p = $ui.LstSongs.SelectedItem.Path
            if ($script:Song -and $script:Song.Path -eq $p) { return }
            Invoke-Safely { Open-Song $p }
        })
    $ui.BtnRescan.Add_Click({ Invoke-Safely { Start-SongScan; Set-Status 'Reading your music folder again...' } })
    $ui.BtnChooseMusic.Add_Click({ Invoke-Safely { Select-MusicFolder } })

    # Drop a song file on the window to open it.
    $window.Add_DragOver({
            param($s, $e)
            $e.Effects = if ($e.Data.GetDataPresent([Windows.DataFormats]::FileDrop)) { 'Copy' } else { 'None' }
            $e.Handled = $true
        })
    $window.Add_Drop({
            param($s, $e)
            $files = @($e.Data.GetData([Windows.DataFormats]::FileDrop))
            $song = $files | Where-Object { $_ -and [RingtoneMaker.Library]::IsAudio($_) } | Select-Object -First 1
            if ($song) { $ui.LstSongs.SelectedItem = $null; Invoke-Safely { Open-Song $song } }
            else { Set-Status 'Drop an MP3, M4A, FLAC or WAV file to open it.' 'Warn' }
        })

    # The waveform: drag a mark, drag across to pick a part, click to move the play line, double-click to play.
    $script:Drag = $null
    $ui.WaveCanvas.Add_SizeChanged({ Invoke-Safely { Update-Wave } })
    $ui.WaveHost.Add_MouseLeftButtonDown({
            param($s, $e)
            if (-not $script:Song -or -not $script:Song.Ready) { return }
            $x = $e.GetPosition($ui.WaveCanvas).X
            $t = Get-TimeAt $x
            if ($e.ClickCount -ge 2) { $script:Drag = $null; Invoke-Safely { Start-Play $t 'Free' }; $e.Handled = $true; return }
            $xs = Get-XAt $script:Sel.Start; $xe = Get-XAt $script:Sel.End
            $ds = [Math]::Abs($x - $xs); $de = [Math]::Abs($x - $xe)
            $what = if ($ds -le 9 -and $ds -le $de) { 'Start' } elseif ($de -le 9) { 'End' } else { 'New' }
            $script:Drag = @{ What = $what; X = $x; T = $t; Moved = $false }
            [void]$ui.WaveHost.CaptureMouse()
            $e.Handled = $true
        })
    $ui.WaveHost.Add_MouseMove({
            param($s, $e)
            if (-not $script:Song -or -not $script:Song.Ready) { return }
            $x = $e.GetPosition($ui.WaveCanvas).X
            $d = $script:Drag
            if (-not $d) {
                $near = ([Math]::Abs($x - (Get-XAt $script:Sel.Start)) -le 9) -or ([Math]::Abs($x - (Get-XAt $script:Sel.End)) -le 9)
                $ui.WaveHost.Cursor = if ($near) { [Windows.Input.Cursors]::SizeWE } else { [Windows.Input.Cursors]::IBeam }
                return
            }
            $t = Get-TimeAt $x
            switch ($d.What) {
                'Start' { Set-Selection $t $script:Sel.End 'Start'; $d.Moved = $true }
                'End' { Set-Selection $script:Sel.Start $t 'End'; $d.Moved = $true }
                default {
                    if (-not $d.Moved -and [Math]::Abs($x - $d.X) -lt 4) { return }
                    $d.Moved = $true
                    if ($t -ge $d.T) { Set-Selection $d.T $t 'End' } else { Set-Selection $t $d.T 'Start' }
                }
            }
        })
    $ui.WaveHost.Add_MouseLeftButtonUp({
            param($s, $e)
            $d = $script:Drag
            $script:Drag = $null
            $ui.WaveHost.ReleaseMouseCapture()
            if (-not $d -or -not $script:Song -or -not $script:Song.Ready) { return }
            if ($d.What -eq 'New' -and -not $d.Moved) {
                # A click: move the play line there (and carry on playing from there if it's playing).
                $script:PlayHead = $d.T
                if ($script:Playing) {
                    if ($script:PlayMode -eq 'Selection' -and ($d.T -lt $script:Sel.Start -or $d.T -ge $script:Sel.End)) { $script:PlayMode = 'Free'; $script:Player.Volume = $script:BaseVolume }
                    $script:Player.Position = [TimeSpan]::FromSeconds($d.T); $script:PlayStarted = Get-Date
                }
                Update-PlayLine
            } elseif ($d.Moved -and $script:Playing -and $script:PlayMode -eq 'Selection' -and $script:PlayHead -ge $script:Sel.End) { Stop-Play -BackToStart }
        })
    $ui.WaveHost.Add_LostMouseCapture({ $script:Drag = $null })

    # Play buttons.
    $ui.BtnPlaySel.Add_Click({ Invoke-Safely { if ($script:Playing -and $script:PlayMode -eq 'Selection') { Stop-Play } else { Start-Play $script:Sel.Start 'Selection' } } })
    $ui.BtnPlayStart.Add_Click({ Invoke-Safely { Start-Play $script:Sel.Start 'Free' } })
    $ui.BtnStop.Add_Click({ Invoke-Safely { Stop-Play } })

    # The marks: boxes (Enter or leaving the box), nudge buttons, Set start / Set end.
    foreach ($pair in @(@($ui.TxtStart, 'Start'), @($ui.TxtEnd, 'End'), @($ui.TxtLength, 'Length'))) {
        $box = $pair[0]; $box.Tag = $pair[1]
        $box.Add_PreviewKeyDown({
                param($s, $e)
                if ($e.Key -eq 'Enter') { $e.Handled = $true; Invoke-Safely { Set-MarkFromBox $s.Tag }; $s.SelectAll() }
                elseif ($e.Key -eq 'Escape') { $e.Handled = $true; Update-Marks; [void]$ui.WaveHost.Focus() }
            })
        $box.Add_LostKeyboardFocus({ param($s, $e) if ($script:Song -and $script:Song.Ready) { Invoke-Safely { Set-MarkFromBox $s.Tag } } })
        $box.Add_GotKeyboardFocus({ param($s, $e) $s.SelectAll() })
    }
    $ui.BtnStartBack.Add_Click({ Invoke-Safely { Move-Mark 'Start' -0.1 } })
    $ui.BtnStartFwd.Add_Click({ Invoke-Safely { Move-Mark 'Start' 0.1 } })
    $ui.BtnEndBack.Add_Click({ Invoke-Safely { Move-Mark 'End' -0.1 } })
    $ui.BtnEndFwd.Add_Click({ Invoke-Safely { Move-Mark 'End' 0.1 } })
    $ui.BtnSetStart.Add_Click({ Invoke-Safely { Set-MarkAtPlayLine 'Start' } })
    $ui.BtnSetEnd.Add_Click({ Invoke-Safely { Set-MarkAtPlayLine 'End' } })

    # Fades, Make it louder, iPhone or Android.
    $ui.SldFadeIn.Add_ValueChanged({
            $ui.TxtFadeIn.Text = '{0} s' -f $ui.SldFadeIn.Value.ToString('0.0', $script:Inv)
            if ($script:Loading) { return }
            $script:Settings.FadeIn = $ui.SldFadeIn.Value
            Invoke-Safely { Update-Marks -KeepBoxes }
        })
    $ui.SldFadeOut.Add_ValueChanged({
            $ui.TxtFadeOut.Text = '{0} s' -f $ui.SldFadeOut.Value.ToString('0.0', $script:Inv)
            if ($script:Loading) { return }
            $script:Settings.FadeOut = $ui.SldFadeOut.Value
            Invoke-Safely { Update-Marks -KeepBoxes }
        })
    $ui.ChkLouder.Add_Click({ $script:Settings.Louder = [bool]$ui.ChkLouder.IsChecked })
    foreach ($rb in $ui.RbIphone, $ui.RbAndroid) {
        $rb.Add_Checked({
                if ($script:Loading) { return }
                $script:Settings.Kind = if ($ui.RbAndroid.IsChecked) { 'Android' } else { 'iPhone' }
                Update-KindInfo
            })
    }
    $ui.BtnSave.Add_Click({ Invoke-Safely { Save-Ringtone } })

    # Ringtones made: the play button on each row, double-click, the buttons and the right-click menu.
    $ui.LstMade.AddHandler([Windows.Controls.Button]::ClickEvent, [Windows.RoutedEventHandler] {
            param($s, $e)
            $b = $e.OriginalSource
            if (-not ($b -is [Windows.Controls.Button]) -or $b.Uid -ne 'Play') { return }
            $row = $b.DataContext
            if (-not ($row -is [RingtoneMaker.MadeRow])) { return }
            $e.Handled = $true
            $ui.LstMade.SelectedItem = $row
            Invoke-Safely { Start-MadePlay $row }
        })
    $ui.LstMade.Add_MouseDoubleClick({
            param($s, $e)
            if ($e.OriginalSource -is [Windows.Controls.Button]) { return }
            $o = Get-RowFromSource $e.OriginalSource
            if ($o -and $o.DataContext) { Invoke-Safely { Start-MadePlay $o.DataContext } }
        })
    $ui.LstMade.Add_SelectionChanged({ Update-MadeEmpty })
    $ui.LstMade.Add_PreviewMouseRightButtonDown({
            param($s, $e)
            $o = Get-RowFromSource $e.OriginalSource
            if ($o) { $o.IsSelected = $true }
        })
    $ui.LstMade.Add_ContextMenuOpening({
            param($s, $e)
            $r = Get-PickedMade
            if (-not $r) { $e.Handled = $true; return }
            $ui.MnuMadePlay.Header = if ($r.Playing) { 'Stop' } else { 'Play' }
            $ui.MnuMadeSong.IsEnabled = [bool]($r.Data.SongPath -and (Test-Path -LiteralPath $r.Data.SongPath))
        })
    $ui.BtnMadeOpen.Add_Click({ Invoke-Safely { Open-Made (Get-PickedMade) } })
    $ui.BtnMadeFolder.Add_Click({ Invoke-Safely { Show-MadeInFolder (Get-PickedMade) } })
    $ui.BtnMadeRemove.Add_Click({ Invoke-Safely { Remove-MadeFromList (Get-PickedMade) } })
    $ui.BtnMadeDelete.Add_Click({ Invoke-Safely { Remove-MadeFile (Get-PickedMade) } })
    $ui.MnuMadePlay.Add_Click({ Invoke-Safely { Start-MadePlay (Get-PickedMade) } })
    $ui.MnuMadeOpen.Add_Click({ Invoke-Safely { Open-Made (Get-PickedMade) } })
    $ui.MnuMadeFolder.Add_Click({ Invoke-Safely { Show-MadeInFolder (Get-PickedMade) } })
    $ui.MnuMadeSong.Add_Click({ $r = Get-PickedMade; if ($r -and $r.Data.SongPath) { $ui.LstSongs.SelectedItem = $null; Invoke-Safely { Open-Song ([string]$r.Data.SongPath) } } })
    $ui.MnuMadeRemove.Add_Click({ Invoke-Safely { Remove-MadeFromList (Get-PickedMade) } })
    $ui.MnuMadeDelete.Add_Click({ Invoke-Safely { Remove-MadeFile (Get-PickedMade) } })
    $ui.BtnOpenOutput.Add_Click({
            $p = Get-OutputFolder
            if (Test-Path -LiteralPath $p -PathType Container) { Start-Process -FilePath 'explorer.exe' -ArgumentList "`"$p`"" }
            else { Set-Status "The ringtones folder ($p) is made when you save your first ringtone." }
        })

    # Keys: Space play/stop, [ and ] set the marks at the play line, F1 Help.
    $window.Add_PreviewKeyDown({
            param($s, $e)
            if ($e.Key -eq 'F1') { $e.Handled = $true; Show-Help; return }
            $focus = [Windows.Input.Keyboard]::FocusedElement
            if ($focus -is [Windows.Controls.TextBox]) { return }
            if ([Windows.Input.Keyboard]::Modifiers -ne [Windows.Input.ModifierKeys]::None) { return }
            if (-not $script:Song -or -not $script:Song.Ready) { return }
            if ($e.Key -eq [Windows.Input.Key]::Space) { $e.Handled = $true; Invoke-Safely { Switch-Play } }
            elseif ($e.Key -eq [Windows.Input.Key]::OemOpenBrackets) { $e.Handled = $true; Invoke-Safely { Set-MarkAtPlayLine 'Start' } }
            elseif ($e.Key -eq [Windows.Input.Key]::OemCloseBrackets) { $e.Handled = $true; Invoke-Safely { Set-MarkAtPlayLine 'End' } }
        })

    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(40)
    $timer.Add_Tick({ try { Invoke-Tick } catch { Write-AppLog "Tick: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)" } })

    $window.Add_ContentRendered({
            Invoke-Safely {
                Update-SongList
                Update-MadeEmpty
                Update-Summary
                $timer.Start()
                Start-SongScan
                if (-not $script:FFmpeg) { Set-Status "FFmpeg is needed to read songs and make ringtones: click Install FFmpeg at the top." 'Warn' }
                elseif (-not (Get-MusicFolder)) { Set-Status 'Choose your music folder on the left, or click Open MP3 to start.' }
                else { Set-Status 'Pick a song on the left.' }
                if ($script:Settings.LastSong -and (Test-Path -LiteralPath $script:Settings.LastSong -PathType Leaf)) { Open-Song $script:Settings.LastSong; Update-SongList }
                if ($env:RM_TEST_HOOK) { . $env:RM_TEST_HOOK }
            }
        })
    $window.Add_Closing({
            $script:Closing = $true
            try { $script:Player.Close(); Stop-MadePlay } catch { Write-Verbose 'player' }
            if ($script:PeakJob) { $script:PeakJob.Cancel() }
            Clear-PlayTemp
            $b = $window.RestoreBounds
            if ($b.Width -gt 0 -and $b.Height -gt 0) {
                $script:Settings.Window = '{0},{1},{2},{3},{4}' -f [int]$b.Left, [int]$b.Top, [int]$b.Width, [int]$b.Height, $(if ($window.WindowState -eq 'Maximized') { 1 } else { 0 })
            }
            Save-AppSetting
            $timer.Stop()
        })
    if ($env:RM_SELFTEST -and (Test-Path -LiteralPath $env:RM_SELFTEST)) { . $env:RM_SELFTEST }   # tests only (tools\Test-Start.ps1, not in the release)
    Write-AppLog "Started v$script:AppVersion from $script:ProgramDir (FFmpeg: $(if ($script:FFmpeg) { $script:FFmpeg } else { 'not found' }))"
    [void]$window.ShowDialog()
} catch {
    $inner = $_.Exception.InnerException
    $where = if ($inner -and $inner.ErrorRecord) { $inner.ErrorRecord.InvocationInfo.PositionMessage + ' ' + $inner.ErrorRecord.ScriptStackTrace } else { $_.InvocationInfo.PositionMessage }
    Write-AppLog "Error: $($_.Exception.Message) $where"
    [void](Show-AppMessage "$script:AppName couldn't start:`n`n$($_.Exception.Message)`n`nDetails are in $script:LogPath" -Owner $null)
    exit 1
}

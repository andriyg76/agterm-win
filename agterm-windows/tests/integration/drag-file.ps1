# drag-file drags $Path from a window of this process to screen point $X,$Y and drops it there, as Explorer does: the
# drop comes from another process, which a window's own-thread hit testing (HTTRANSPARENT) does not see. It needs an STA
# host (Windows PowerShell), the console desktop and the mouse. DoDragDrop runs its own loop, which only input ends, so
# a watchdog thread releases the button and exits after $Seconds; each step is printed as it happens.
param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][int]$X, [Parameter(Mandatory)][int]$Y, [int]$Seconds = 15)
Add-Type -AssemblyName System.Windows.Forms
Add-Type @"
using System; using System.Runtime.InteropServices; using System.Threading;
public static class DragInput {
    [StructLayout(LayoutKind.Sequential)] struct POINT { public int X, Y; }
    [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr value);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll")] static extern void mouse_event(uint flags, int dx, int dy, uint data, UIntPtr extra);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd, IntPtr pid);
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint from, uint to, bool attach);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr hwnd);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    public static void Say(string line) { Console.Out.WriteLine(line); Console.Out.Flush(); }
    // OLE's drag loop hears the mouse through its capture, which a background window keeps only over itself; joining the
    // foreground thread's input lifts the foreground lock without a key press another window would see
    public static bool Front(IntPtr hwnd) {
        uint me = GetCurrentThreadId(), them = GetWindowThreadProcessId(GetForegroundWindow(), IntPtr.Zero);
        bool joined = them != 0 && them != me && AttachThreadInput(me, them, true);
        SetForegroundWindow(hwnd);
        BringWindowToTop(hwnd);
        if (joined) AttachThreadInput(me, them, false);
        return GetForegroundWindow() == hwnd;
    }
    static string At() { POINT p; return GetCursorPos(out p) ? p.X + "," + p.Y : "unknown"; }
    public static void Down(int x, int y) {
        Say("move to " + x + "," + y + " " + SetCursorPos(x, y) + ", cursor at " + At());
        mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
    }
    public static void Release() { mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero); }
    public static void Watchdog(int seconds) {
        new Thread(() => {
            Thread.Sleep(seconds * 1000);
            Release();
            Say("watchdog: the drag did not end in " + seconds + " s, cursor at " + At());
            Environment.Exit(3);
        }) { IsBackground = true }.Start();
    }
    public static void MoveAndRelease(int x0, int y0, int x1, int y1) {
        new Thread(() => {
            Thread.Sleep(300);
            for (int i = 1; i <= 20; i++) {
                SetCursorPos(x0 + (x1 - x0) * i / 20, y0 + (y1 - y0) * i / 20);
                mouse_event(0x0001, 0, 0, 0, UIntPtr.Zero);
                Thread.Sleep(30);
            }
            Say("moved, cursor at " + At());
            Thread.Sleep(300);
            Release();
            Say("released");
        }) { IsBackground = true }.Start();
    }
}
"@
[void][DragInput]::SetProcessDpiAwarenessContext([IntPtr]-4)
[DragInput]::Watchdog($Seconds)
$form = New-Object System.Windows.Forms.Form
$form.StartPosition = "Manual"; $form.Location = New-Object System.Drawing.Point(8, 8); $form.Size = New-Object System.Drawing.Size(160, 100)
$form.TopMost = $true; $form.Text = "drag-file"
$form.Add_Shown({
    $from = $form.PointToScreen((New-Object System.Drawing.Point(50, 30)))
    [DragInput]::Say("shown, foreground $([DragInput]::Front($form.Handle))")
    [DragInput]::Down($from.X, $from.Y)
    [DragInput]::MoveAndRelease($from.X, $from.Y, $X, $Y)
    $files = New-Object System.Collections.Specialized.StringCollection
    [void]$files.Add($Path)
    $data = New-Object System.Windows.Forms.DataObject
    $data.SetFileDropList($files)
    $effect = $form.DoDragDrop($data, [System.Windows.Forms.DragDropEffects]::Copy)
    [DragInput]::Say("drop effect $effect")
    $form.Close()
})
try { [System.Windows.Forms.Application]::Run($form) } finally { [DragInput]::Release() }

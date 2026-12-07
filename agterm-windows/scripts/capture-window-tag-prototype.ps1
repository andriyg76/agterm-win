# Builds agterm-win if needed, launches it, sets window tags via agtermctl, saves title-bar screenshots (prototype).
param(
    [string]$OutDir = (Join-Path $PSScriptRoot "..\prototype-shots\window-tag"),
    [string]$BuildConfig = "debug"
)
$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot -Parent
$repoRoot = Split-Path $root -Parent
Push-Location $root
try {
    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
    & swift build -c $BuildConfig --product agterm-win
    if ($LASTEXITCODE) { throw "swift build failed" }
    $exe = Join-Path $root ".build\$BuildConfig\agterm-win.exe"
    if (-not (Test-Path $exe)) { $exe = Join-Path $root ".build\x86_64-unknown-windows-msvc\$BuildConfig\agterm-win.exe" }
    if (-not (Test-Path $exe)) { throw "agterm-win.exe not found under .build" }

    Add-Type @'
using System;
using System.Drawing;
using System.Runtime.InteropServices;
public static class WinShot {
  [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hWnd, IntPtr hdc, uint flags);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT r);
  [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr hWnd, out RECT r);
  [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr hWnd, ref POINT pt);
  [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
  public static void Save(IntPtr w, string path) {
    RECT wr, cr; GetWindowRect(w, out wr); GetClientRect(w, out cr);
    var pt = new POINT { X = 0, Y = 0 }; ClientToScreen(w, ref pt);
    int h = Math.Min(120, cr.Bottom - cr.Top);
    int wpx = Math.Min(900, cr.Right - cr.Left);
    using (var bmp = new Bitmap(wpx, h)) {
      using (var g = Graphics.FromImage(bmp)) {
        var hdc = g.GetHdc();
        PrintWindow(w, hdc, 2);
        g.ReleaseHdc(hdc);
      }
      bmp.Save(path, System.Drawing.Imaging.ImageFormat.Png);
    }
  }
}
'@

    function Invoke-Agtermctl {
        param([string[]]$Args)
        & swift run -c $BuildConfig --package-path (Join-Path $repoRoot "agtermCore") agtermctl @Args
        if ($LASTEXITCODE) { throw "agtermctl failed: $Args" }
    }

    $scenarios = @(
        @{ Name = "teal-only"; Tag = @("window", "tag", "teal") },
        @{ Name = "prod-teal"; Tag = @("window", "tag", "teal", "--text", "prod") }
    )
    foreach ($s in $scenarios) {
        $proc = Start-Process -FilePath $exe -PassThru -WindowStyle Normal
        Start-Sleep -Seconds 4
        Invoke-Agtermctl -Args $s.Tag
        Start-Sleep -Milliseconds 500
        $hwnd = $proc.MainWindowHandle
        for ($i = 0; $i -lt 30 -and $hwnd -eq [IntPtr]::Zero; $i++) {
            Start-Sleep -Milliseconds 200
            $proc.Refresh()
            $hwnd = $proc.MainWindowHandle
        }
        if ($hwnd -eq [IntPtr]::Zero) { $proc | Stop-Process -Force; throw "no main window for $($s.Name)" }
        $pathSidebar = Join-Path $OutDir "$($s.Name)-sidebar.png"
        [WinShot]::Save($hwnd, $pathSidebar)
        Write-Host "saved $pathSidebar"
        Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 1
    }
    Write-Host "shots under $OutDir"
} finally {
    Pop-Location
}
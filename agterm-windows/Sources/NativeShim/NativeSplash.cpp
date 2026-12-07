#include "NativeShim.h"

#include <windows.h>
#include <dwmapi.h>
#include <shellscalingapi.h>
#include <wchar.h>

// The launch banner runs on a thread of its own with its own message loop, so it paints, animates and answers the
// system while the main thread is still busy starting; nt_splash_close ends it from any thread.

namespace {

const wchar_t *const splashClass = L"agterm-splash";
const UINT_PTR animationTimer = 1;
const int baseWidth = 380, baseHeight = 150;

SRWLOCK statusLock = SRWLOCK_INIT;
wchar_t statusText[256] = L"Starting…";
HWND volatile splashWindow = nullptr;
HANDLE splashReady = nullptr;
volatile LONG closeRequested = 0;

struct Splash {
    UINT dpi = 96;
    HFONT title = nullptr;
    HFONT status = nullptr;
    HICON icon = nullptr;
    int tick = 0;
};
Splash splash;

int scaled(int value) { return MulDiv(value, static_cast<int>(splash.dpi), 96); }

void releaseResources() {
    if (splash.title) DeleteObject(splash.title);
    if (splash.status) DeleteObject(splash.status);
    if (splash.icon) DestroyIcon(splash.icon);
    splash.title = splash.status = nullptr;
    splash.icon = nullptr;
}

HFONT font(int points, int weight) {
    return CreateFontW(-MulDiv(points, static_cast<int>(splash.dpi), 72), 0, 0, 0, weight, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
                       OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, L"Segoe UI");
}

void makeResources() {
    releaseResources();
    splash.title = font(18, FW_SEMIBOLD);
    splash.status = font(10, FW_NORMAL);
    int size = scaled(48);
    splash.icon = static_cast<HICON>(LoadImageW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(nt_app_icon_group()), IMAGE_ICON, size, size, 0));
}

void paint(HWND window) {
    PAINTSTRUCT ps;
    HDC target = BeginPaint(window, &ps);
    RECT client;
    GetClientRect(window, &client);
    int width = client.right, height = client.bottom;
    HDC dc = CreateCompatibleDC(target);
    HBITMAP bitmap = CreateCompatibleBitmap(target, width, height);
    HGDIOBJ previousBitmap = SelectObject(dc, bitmap);

    HBRUSH background = CreateSolidBrush(RGB(0x1e, 0x1e, 0x22));
    FillRect(dc, &client, background);
    DeleteObject(background);

    int margin = scaled(24), iconSize = scaled(48);
    if (splash.icon) DrawIconEx(dc, margin, margin, splash.icon, iconSize, iconSize, 0, nullptr, DI_NORMAL);

    SetBkMode(dc, TRANSPARENT);
    int textLeft = margin + iconSize + scaled(16);
    RECT titleRect{textLeft, margin, width - margin, margin + iconSize};
    HGDIOBJ previousFont = SelectObject(dc, splash.title);
    SetTextColor(dc, RGB(0xee, 0xee, 0xf0));
    DrawTextW(dc, L"agterm", -1, &titleRect, DT_SINGLELINE | DT_VCENTER | DT_LEFT | DT_NOPREFIX);

    wchar_t line[256];
    AcquireSRWLockShared(&statusLock);
    wcscpy_s(line, statusText);
    ReleaseSRWLockShared(&statusLock);
    SelectObject(dc, splash.status);
    SetTextColor(dc, RGB(0xa8, 0xa8, 0xb0));
    int statusTop = margin + iconSize + scaled(14);
    RECT statusRect{margin, statusTop, width - margin, statusTop + scaled(20)};
    DrawTextW(dc, line, -1, &statusRect, DT_SINGLELINE | DT_LEFT | DT_NOPREFIX | DT_END_ELLIPSIS);
    SelectObject(dc, previousFont);

    // an indeterminate bar: a segment sweeping the track says the launch is alive while the status line holds
    int trackTop = height - scaled(18), trackHeight = scaled(3);
    RECT track{margin, trackTop, width - margin, trackTop + trackHeight};
    HBRUSH trackBrush = CreateSolidBrush(RGB(0x34, 0x34, 0x3a));
    FillRect(dc, &track, trackBrush);
    DeleteObject(trackBrush);
    int trackWidth = track.right - track.left, segment = trackWidth / 4;
    int travel = trackWidth + segment, offset = (splash.tick * scaled(4)) % travel - segment;
    RECT bar{track.left + (offset < 0 ? 0 : offset), track.top, track.left + offset + segment, track.bottom};
    if (bar.right > track.right) bar.right = track.right;
    if (bar.right > bar.left) {
        HBRUSH barBrush = CreateSolidBrush(RGB(0x5b, 0x9b, 0xf8));
        FillRect(dc, &bar, barBrush);
        DeleteObject(barBrush);
    }

    BitBlt(target, 0, 0, width, height, dc, 0, 0, SRCCOPY);
    SelectObject(dc, previousBitmap);
    DeleteObject(bitmap);
    DeleteDC(dc);
    EndPaint(window, &ps);
}

LRESULT CALLBACK procedure(HWND window, UINT message, WPARAM wParam, LPARAM lParam) {
    switch (message) {
    case WM_PAINT:
        paint(window);
        return 0;
    case WM_ERASEBKGND:
        return 1;
    case WM_TIMER:
        if (wParam == animationTimer) {
            splash.tick++;
            InvalidateRect(window, nullptr, FALSE);
        }
        return 0;
    case WM_DPICHANGED: {
        splash.dpi = HIWORD(wParam);
        makeResources();
        const RECT *suggested = reinterpret_cast<const RECT *>(lParam);
        SetWindowPos(window, nullptr, suggested->left, suggested->top, suggested->right - suggested->left,
                     suggested->bottom - suggested->top, SWP_NOZORDER | SWP_NOACTIVATE);
        InvalidateRect(window, nullptr, FALSE);
        return 0;
    }
    case WM_MOUSEACTIVATE:
        return MA_NOACTIVATE;
    case WM_CLOSE:
        DestroyWindow(window);
        return 0;
    case WM_DESTROY:
        KillTimer(window, animationTimer);
        releaseResources();
        PostQuitMessage(0);
        return 0;
    }
    return DefWindowProcW(window, message, wParam, lParam);
}

DWORD WINAPI run(void *) {
    SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    HINSTANCE instance = GetModuleHandleW(nullptr);
    WNDCLASSEXW windowClass{};
    windowClass.cbSize = sizeof(windowClass);
    windowClass.lpfnWndProc = procedure;
    windowClass.hInstance = instance;
    windowClass.hCursor = LoadCursorW(nullptr, MAKEINTRESOURCEW(32650)); // IDC_APPSTARTING, whose macro is narrow without UNICODE
    windowClass.lpszClassName = splashClass;
    RegisterClassExW(&windowClass);

    // the monitor the user started from, where the first window opens unless it remembers another
    POINT cursor{};
    GetCursorPos(&cursor);
    HMONITOR monitor = MonitorFromPoint(cursor, MONITOR_DEFAULTTOPRIMARY);
    UINT dpiX = 96, dpiY = 96;
    if (SUCCEEDED(GetDpiForMonitor(monitor, MDT_EFFECTIVE_DPI, &dpiX, &dpiY))) splash.dpi = dpiX;
    MONITORINFO info{};
    info.cbSize = sizeof(info);
    GetMonitorInfoW(monitor, &info);
    int width = scaled(baseWidth), height = scaled(baseHeight);
    RECT work = info.rcWork;
    int x = work.left + (work.right - work.left - width) / 2, y = work.top + (work.bottom - work.top - height) / 2;

    makeResources();
    HWND window = CreateWindowExW(WS_EX_TOOLWINDOW | WS_EX_TOPMOST | WS_EX_NOACTIVATE, splashClass, L"agterm", WS_POPUP, x, y, width,
                                  height, nullptr, nullptr, instance, nullptr);
    if (!window) {
        releaseResources();
        SetEvent(splashReady);
        return 0;
    }
    DWORD corner = 2; // DWMWA_WINDOW_CORNER_PREFERENCE: DWMWCP_ROUND, Windows 11 only; older systems ignore it
    DwmSetWindowAttribute(window, 33, &corner, sizeof(corner));
    splashWindow = window;
    SetEvent(splashReady);
    if (InterlockedCompareExchange(&closeRequested, 0, 0)) {
        DestroyWindow(window);
    } else {
        ShowWindow(window, SW_SHOWNOACTIVATE);
        UpdateWindow(window);
        SetTimer(window, animationTimer, 30, nullptr);
    }
    MSG message;
    while (GetMessageW(&message, nullptr, 0, 0) > 0) {
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
    splashWindow = nullptr;
    return 0;
}

} // namespace

extern "C" void nt_splash_show(void) {
    if (splashReady) return;
    splashReady = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    HANDLE thread = CreateThread(nullptr, 0, run, nullptr, 0, nullptr);
    if (!thread) return;
    CloseHandle(thread);
    // a moment for the window to exist, so an early close finds it; the banner never holds the launch longer
    WaitForSingleObject(splashReady, 500);
}

extern "C" void nt_splash_status(const uint16_t *text) {
    AcquireSRWLockExclusive(&statusLock);
    wcsncpy_s(statusText, reinterpret_cast<const wchar_t *>(text), _TRUNCATE);
    ReleaseSRWLockExclusive(&statusLock);
    if (HWND window = splashWindow) InvalidateRect(window, nullptr, FALSE);
}

extern "C" void nt_splash_close(void) {
    InterlockedExchange(&closeRequested, 1);
    if (HWND window = splashWindow) PostMessageW(window, WM_CLOSE, 0, 0);
}

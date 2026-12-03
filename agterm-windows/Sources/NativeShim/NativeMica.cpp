#include "NativeMica.h"

#include <dwmapi.h>

namespace {

constexpr wchar_t micaProp[] = L"agterm.mica";
constexpr DWORD backdropType = 38;  // DWMWA_SYSTEMBACKDROP_TYPE
constexpr int mainWindowBackdrop = 2;  // DWMSBT_MAINWINDOW, Mica

DWORD build() {
    using GetVersion = LONG(WINAPI *)(OSVERSIONINFOW *);
    static DWORD number = [] {
        OSVERSIONINFOW info{};
        info.dwOSVersionInfoSize = sizeof(info);
        // GetVersionExW reports the manifest's version, which the unmanifested executable has none of
        auto get = reinterpret_cast<GetVersion>(GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "RtlGetVersion"));
        return get && get(&info) == 0 ? info.dwBuildNumber : 0UL;
    }();
    return number;
}

bool highContrast() {
    HIGHCONTRASTW contrast{};
    contrast.cbSize = sizeof(contrast);
    return SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof(contrast), &contrast, 0) && (contrast.dwFlags & HCF_HIGHCONTRASTON);
}

}  // namespace

namespace mica {

bool available() { return build() >= 22621 && !highContrast(); }

bool enable(HWND window, MARGINS margins) {
    if (!window) return false;
    bool use = available();
    // Windows 10 and Server keep their frame untouched
    if (!use && !GetPropW(window, micaProp)) return false;
    int type = use ? mainWindowBackdrop : 1;  // DWMSBT_NONE
    MARGINS none{};
    DwmSetWindowAttribute(window, backdropType, &type, sizeof(type));
    DwmExtendFrameIntoClientArea(window, use ? &margins : &none);
    if (use) {
        // a caption color covers the backdrop
        COLORREF unset = 0xFFFFFFFF;  // DWMWA_COLOR_DEFAULT
        DwmSetWindowAttribute(window, 35 /* DWMWA_CAPTION_COLOR */, &unset, sizeof(unset));
        SetPropW(window, micaProp, reinterpret_cast<HANDLE>(1));
    } else {
        RemovePropW(window, micaProp);
    }
    return use;
}

bool on(HWND window) { return window && GetPropW(GetAncestor(window, GA_ROOT), micaProp); }

Keyed::Keyed(HWND window, HDC dc, const RECT &area, COLORREF color) : target(dc), key(color) {
    if (!on(window) || area.right <= area.left || area.bottom <= area.top) return;
    static bool ready = SUCCEEDED(BufferedPaintInit());
    if (!ready) return;
    BP_PAINTPARAMS params{};
    params.cbSize = sizeof(params);
    buffer = BeginBufferedPaint(dc, &area, BPBF_TOPDOWNDIB, &params, &memory);
    if (!buffer) memory = nullptr;
}

Keyed::~Keyed() {
    if (!buffer) return;
    RGBQUAD *bits = nullptr;
    int row = 0;
    RECT area{};
    if (SUCCEEDED(GetBufferedPaintBits(buffer, &bits, &row)) && SUCCEEDED(GetBufferedPaintTargetRect(buffer, &area))) {
        const DWORD transparent = static_cast<DWORD>(GetRValue(key)) << 16 | static_cast<DWORD>(GetGValue(key)) << 8 | GetBValue(key);
        auto *pixels = reinterpret_cast<DWORD *>(bits);
        for (int y = 0; y < area.bottom - area.top; ++y) {
            DWORD *line = pixels + y * row;
            for (int x = 0; x < area.right - area.left; ++x) {
                DWORD color = line[x] & 0x00FFFFFF;
                line[x] = color == transparent ? 0 : color | 0xFF000000;
            }
        }
    }
    EndBufferedPaint(buffer, TRUE);
}

}  // namespace mica

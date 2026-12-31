#include "NativeShim.h"
#include "NativeStrings.h"
#include "NativeChrome.h"

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <commctrl.h>

extern "C" int32_t nt_animations_enabled(void) {
    BOOL enabled = TRUE;
    return SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &enabled, 0) && !enabled ? 0 : 1;
}

extern "C" int32_t nt_track_menu(void *menu, void *owner, int32_t x, int32_t y) {
    // TPM_RETURNCMD puts the command in the BOOL result, which Swift's WinSDK import narrows to Bool
    return TrackPopupMenu(static_cast<HMENU>(menu), TPM_RETURNCMD | TPM_RIGHTBUTTON, x, y, 0, static_cast<HWND>(owner), nullptr);
}

namespace {

// setFont gives `window` Segoe UI `pixels` high at 96 DPI, scaled to `dpi`; the find bar's is 10 points.
void setFont(HWND window, uint32_t dpi, double pixels = 40.0 / 3) {
    HFONT font = CreateFontW(-static_cast<int>(pixels * dpi / 96 + 0.5), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
                             OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, L"Segoe UI");
    auto previous = reinterpret_cast<HFONT>(SendMessageW(window, WM_GETFONT, 0, 0));
    SendMessageW(window, WM_SETFONT, reinterpret_cast<WPARAM>(font), TRUE);
    if (previous) DeleteObject(previous);
}

LRESULT CALLBACK findBarProcedure(HWND edit, UINT message, WPARAM wParam, LPARAM lParam, UINT_PTR, DWORD_PTR) {
    if (message == WM_KEYDOWN && (wParam == VK_RETURN || wParam == VK_ESCAPE)) {
        // Shift picks Enter's direction only: the palette reads NT_FIND_CLOSE's wParam 1 as its field losing focus
        bool shift = wParam == VK_RETURN && GetKeyState(VK_SHIFT) < 0;
        PostMessageW(GetParent(edit), wParam == VK_RETURN ? NT_FIND_NEXT : NT_FIND_CLOSE, shift, 0);
        return 0;
    }
    // the edit control beeps on the WM_CHAR of Enter and Escape
    if (message == WM_CHAR && (wParam == '\r' || wParam == 27)) return 0;
    if (message == WM_NCDESTROY) RemoveWindowSubclass(edit, findBarProcedure, 1);
    return DefSubclassProc(edit, message, wParam, lParam);
}

}  // namespace

extern "C" void *nt_find_bar_create(void *parent, uint32_t dpi) { return nt_find_field_create(parent, dpi, 1); }

extern "C" void nt_find_bar_set_dpi(void *bar, uint32_t dpi) { setFont(static_cast<HWND>(bar), dpi); }

void *nt_find_field_create(void *parent, uint32_t dpi, int32_t border) {
    // only comctl32 6's EDIT draws a cue banner: the find bar's "Find", a palette's hint and a pick's --prompt
    uintptr_t cookie = 0;
    bool active = nt_common_controls_activate(&cookie);
    // the edit keeps the border it is created with, whatever its style says later
    HWND edit = CreateWindowExW(0, L"EDIT", L"", WS_CHILD | (border ? WS_BORDER : 0) | ES_AUTOHSCROLL, 0, 0, 100, 24,
                                static_cast<HWND>(parent), nullptr, GetModuleHandleW(nullptr), nullptr);
    if (active) nt_common_controls_deactivate(cookie);
    if (!edit) return nullptr;
    SetWindowSubclass(edit, findBarProcedure, 1, 0);
    SendMessageW(edit, EM_SETCUEBANNER, TRUE, reinterpret_cast<LPARAM>(nt::text("shim.find", L"Find")));
    setFont(edit, dpi);
    return edit;
}

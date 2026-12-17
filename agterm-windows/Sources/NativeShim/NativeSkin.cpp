#include "NativeShim.h"
#include "NativeChrome.h"
#include "NativeDraw.h"
#include "NativeMica.h"

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <commctrl.h>
#include <dwmapi.h>
#include <uxtheme.h>

// A window of standard controls drawn as the cards draw theirs (NativeDraw): the controls stay real, so the keyboard,
// UIA and the integration cases keep working, and only their painting changes.

namespace {

using InitCommonControlsExFn = BOOL(WINAPI *)(const INITCOMMONCONTROLSEX *);

constexpr UINT_PTR skinSubclass = 3;  // above the find bar's (1) and the palette's (2)
// a framed child's kind, 1 for a one-line edit and 2 for a taller field, whose inset frameInset gives
constexpr wchar_t framedProp[] = L"agterm.skin.frame";

enum class Kind { push, toggle, combo, navigation, framed, spin };

struct Control {
    Kind kind;
    int hot = -1;  // the hovered navigation row or spin half, or 0 while another control is hovered
};

struct Brushes {
    COLORREF window = CLR_INVALID, field = CLR_INVALID;
    HBRUSH windowBrush = nullptr, fieldBrush = nullptr;
} brushes;

HBRUSH brush(COLORREF color, COLORREF &current, HBRUSH &cached) {
    if (cached && current == color) return cached;
    if (cached) DeleteObject(cached);
    current = color;
    cached = CreateSolidBrush(color);
    return cached;
}

COLORREF background() { return nt_chrome_surface_bg(); }
COLORREF fieldColor() { return draw::colors(background()).field; }
HBRUSH windowBrush() { return brush(background(), brushes.window, brushes.windowBrush); }
HBRUSH fieldBrush() { return brush(fieldColor(), brushes.field, brushes.fieldBrush); }

bool isClass(HWND window, const wchar_t *name) {
    wchar_t found[32];
    return GetClassNameW(window, found, 32) && lstrcmpiW(found, name) == 0;
}

LONG buttonType(HWND button) { return GetWindowLongW(button, GWL_STYLE) & BS_TYPEMASK; }
bool isCheckBox(HWND button) { return buttonType(button) == BS_CHECKBOX || buttonType(button) == BS_AUTOCHECKBOX; }
bool isPushButton(HWND button) { return buttonType(button) == BS_PUSHBUTTON || buttonType(button) == BS_DEFPUSHBUTTON; }
HFONT fontOf(HWND window) { return reinterpret_cast<HFONT>(SendMessageW(window, WM_GETFONT, 0, 0)); }

constexpr wchar_t micaEdgeProp[] = L"agterm.skin.micaEdge";

// navigationMica puts Mica behind the section list, the whole left column up to its divider, as Windows 11's own
// Settings has it; the page stays solid, its edits drawing text Mica would show through. The column's width is kept so
// a move to another DPI, which lays it out again, extends the frame anew.
void navigationMica(HWND tabs) {
    HWND window = GetParent(tabs);
    RECT rect;
    GetWindowRect(tabs, &rect);
    MapWindowPoints(nullptr, window, reinterpret_cast<POINT *>(&rect), 2);
    auto edge = reinterpret_cast<intptr_t>(GetPropW(window, micaEdgeProp));
    intptr_t wanted = rect.right - 1;  // the divider, drawn in the column's last pixel, stays solid
    if (edge == wanted) return;
    if (mica::enable(window, MARGINS{static_cast<int>(wanted), 0, 0, 0})) SetPropW(window, micaEdgeProp, reinterpret_cast<HANDLE>(wanted));
}

// navigationRow is the tab under `y` in the navigation list, -1 between and past them.
int rowHeight(HWND tabs) { return draw::scaled(tabs, 36); }
int rowsTop(HWND tabs) { return draw::scaled(tabs, 4); }
int navigationRow(HWND tabs, int y) {
    if (y < rowsTop(tabs)) return -1;
    int row = (y - rowsTop(tabs)) / rowHeight(tabs);
    return row < TabCtrl_GetItemCount(tabs) ? row : -1;
}

// spinHalf is the half of a horizontal up-down under `x`: 0 lowers, 1 raises.
int spinHalf(HWND spin, int x) {
    RECT client;
    GetClientRect(spin, &client);
    return x < (client.right - client.left) / 2 ? 0 : 1;
}

// selectNavigation selects `row` as a click on its tab does: TCN_SELCHANGING may refuse it, TCN_SELCHANGE follows it.
void selectNavigation(HWND tabs, int row) {
    if (row == TabCtrl_GetCurSel(tabs)) return;
    HWND parent = GetParent(tabs);
    NMHDR header{tabs, static_cast<UINT_PTR>(GetDlgCtrlID(tabs)), static_cast<UINT>(TCN_SELCHANGING)};
    if (SendMessageW(parent, WM_NOTIFY, header.idFrom, reinterpret_cast<LPARAM>(&header))) return;
    TabCtrl_SetCurSel(tabs, row);
    header.code = static_cast<UINT>(TCN_SELCHANGE);
    SendMessageW(parent, WM_NOTIFY, header.idFrom, reinterpret_cast<LPARAM>(&header));
    InvalidateRect(tabs, nullptr, FALSE);
}

// The tab control is drawn as a vertical navigation list, Settings' left column; it keeps its selection, its arrow keys
// and its TCN_SELCHANGE, and paintNavigation and the clicks below stand in for its horizontal tabs.
void paintNavigation(HWND tabs, HDC dc, int hot) {
    RECT client;
    GetClientRect(tabs, &client);
    draw::Colors colors = draw::colors(background());
    int count = TabCtrl_GetItemCount(tabs), selected = TabCtrl_GetCurSel(tabs);
    int pad = draw::scaled(tabs, 8), gap = draw::scaled(tabs, 4), height = rowHeight(tabs), top = rowsTop(tabs);
    float radius = static_cast<float>(draw::scaled(tabs, 4));
    auto rowRect = [&](int index) {
        return RECT{pad, top + index * height, client.right - pad - 1, top + (index + 1) * height - gap};
    };
    {
        draw::Painter painter(dc, client);
        painter.fill(client, colors.background);
        painter.fill(RECT{client.right - 1, client.top, client.right, client.bottom}, colors.border);
        for (int index = 0; index < count; ++index) {
            RECT row = rowRect(index);
            if (index == selected) {
                COLORREF lit = nt_chrome_pal_sel();
                painter.round(row, radius, lit, colors.text, draw::showsFocus(tabs) ? static_cast<float>(draw::scaled(tabs, 2)) : 0);
                int middle = (row.top + row.bottom) / 2, half = draw::scaled(tabs, 8);
                RECT bar{row.left + draw::scaled(tabs, 3), middle - half, row.left + draw::scaled(tabs, 6), middle + half};
                painter.round(bar, static_cast<float>(draw::scaled(tabs, 1)), colors.accent, colors.accent, 0);
            } else if (index == hot) {
                painter.round(row, radius, colors.neutralHot, colors.neutralHot, 0);
            }
        }
    }
    for (int index = 0; index < count; ++index) {
        wchar_t text[64] = {};
        TCITEMW item{};
        item.mask = TCIF_TEXT;
        item.pszText = text;
        item.cchTextMax = 64;
        SendMessageW(tabs, TCM_GETITEMW, index, reinterpret_cast<LPARAM>(&item));
        RECT row = rowRect(index);
        row.left += draw::scaled(tabs, 16);
        draw::label(dc, fontOf(tabs), index == selected ? nt_chrome_sel_text() : draw::mix(colors.text, colors.background, 0.15), text, row,
                    DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS);
    }
}

void paint(HWND window, HDC dc, const Control &control) {
    bool hot = control.hot == 0;
    switch (control.kind) {
    case Kind::push: {
        bool pressed = SendMessageW(window, BM_GETSTATE, 0, 0) & BST_PUSHED;
        draw::pushButton(window, dc, background(), hot, pressed, draw::showsFocus(window), buttonType(window) == BS_DEFPUSHBUTTON, fontOf(window));
        break;
    }
    case Kind::toggle: draw::toggle(window, dc, background(), hot, fontOf(window)); break;
    case Kind::spin: {
        bool held = GetCapture() == window && (GetKeyState(VK_LBUTTON) & 0x8000);
        draw::spinButtons(window, dc, background(), control.hot, held ? control.hot : -1);
        break;
    }
    case Kind::combo: draw::comboBox(window, dc, background(), hot, fontOf(window)); break;
    case Kind::navigation: paintNavigation(window, dc, control.hot); break;
    case Kind::framed: break;
    }
}

// frameInset is a framed child's inset between its slot and the field drawn around it, at its DPI now, so a move to
// another monitor's scale takes the new one
SIZE frameInset(HWND child) {
    bool tall = reinterpret_cast<uintptr_t>(GetPropW(child, framedProp)) == 2;
    return SIZE{draw::scaled(child, tall ? 4 : 6), draw::scaled(child, tall ? 4 : 3)};
}

RECT frameOf(HWND child) {
    SIZE inset = frameInset(child);
    RECT rect;
    GetWindowRect(child, &rect);
    MapWindowPoints(nullptr, GetParent(child), reinterpret_cast<POINT *>(&rect), 2);
    InflateRect(&rect, inset.cx, inset.cy);
    return rect;
}

void invalidateFrame(HWND child) {
    RECT frame = frameOf(child);
    InvalidateRect(GetParent(child), &frame, TRUE);
}

void hover(HWND window, Control &control, int hot) {
    if (control.hot == hot) return;
    if (control.hot < 0) {
        TRACKMOUSEEVENT track{sizeof(track), TME_LEAVE, window, HOVER_DEFAULT};
        TrackMouseEvent(&track);
    }
    control.hot = hot;
    InvalidateRect(window, nullptr, FALSE);
}

LRESULT CALLBACK controlProcedure(HWND window, UINT message, WPARAM wParam, LPARAM lParam, UINT_PTR, DWORD_PTR data) {
    auto *control = reinterpret_cast<Control *>(data);
    bool framed = control->kind == Kind::framed, navigation = control->kind == Kind::navigation, spin = control->kind == Kind::spin;
    switch (message) {
    case WM_ERASEBKGND:
        if (framed) break;
        return 1;
    case WM_PAINT: {
        if (framed) break;
        if (navigation && mica::available()) navigationMica(window);
        PAINTSTRUCT ps;
        HDC dc = BeginPaint(window, &ps);
        if (navigation) {
            RECT client;
            GetClientRect(window, &client);
            mica::Keyed keyed(window, dc, client, background());
            paint(window, keyed.dc(), *control);
        } else {
            paint(window, dc, *control);
        }
        EndPaint(window, &ps);
        return 0;
    }
    case WM_PRINTCLIENT:
        if (framed) break;
        paint(window, reinterpret_cast<HDC>(wParam), *control);
        return 0;
    case WM_NCHITTEST:
        // the tab control answers HTTRANSPARENT off its own horizontal tabs, which would pass the list's clicks to Settings
        if (navigation) return HTCLIENT;
        break;
    case WM_MOUSEMOVE:
        if (!framed) {
            int x = static_cast<short>(LOWORD(lParam)), y = static_cast<short>(HIWORD(lParam));
            hover(window, *control, navigation ? navigationRow(window, y) : spin ? spinHalf(window, x) : 0);
        }
        break;
    case WM_MOUSELEAVE:
        if (!framed) {
            control->hot = 0;  // so hover() below arms no new tracking
            hover(window, *control, -1);
        }
        break;
    case WM_LBUTTONDOWN:
    case WM_LBUTTONDBLCLK:
        if (spin) {
            LRESULT result = DefSubclassProc(window, message, wParam, lParam);
            InvalidateRect(window, nullptr, FALSE);
            return result;
        }
        if (!navigation) break;
        if (int row = navigationRow(window, static_cast<short>(HIWORD(lParam))); row >= 0) {
            SetFocus(window);
            selectNavigation(window, row);
        }
        return 0;
    case WM_KEYDOWN: {
        if (!navigation) break;
        if (wParam == VK_DOWN || wParam == VK_UP) wParam = wParam == VK_DOWN ? VK_RIGHT : VK_LEFT;
        LRESULT result = DefSubclassProc(window, message, wParam, lParam);
        // the tab control invalidates only its own horizontal tabs, which clips the list's repaint to them
        InvalidateRect(window, nullptr, FALSE);
        return result;
    }
    case WM_WINDOWPOSCHANGING: {
        auto *position = reinterpret_cast<WINDOWPOS *>(lParam);
        if (!framed || (position->flags & (SWP_NOMOVE | SWP_NOSIZE))) break;
        SIZE inset = frameInset(window);
        position->x += inset.cx;
        position->y += inset.cy;
        position->cx -= 2 * inset.cx;
        position->cy -= 2 * inset.cy;
        break;
    }
    case WM_COMMAND: {
        // an editable combo's edit reports its focus to the combo, whose frame shows it
        if (control->kind != Kind::combo) break;
        LRESULT result = DefSubclassProc(window, message, wParam, lParam);
        InvalidateRect(window, nullptr, FALSE);
        return result;
    }
    case WM_SETFOCUS:
    case WM_KILLFOCUS:
    case WM_SHOWWINDOW:
    case WM_ENABLE:
    case WM_SETTEXT:
    case WM_UPDATEUISTATE:
    case WM_LBUTTONUP:
    case BM_SETCHECK:
    case BM_SETSTATE:
    case BM_SETSTYLE:
    case CB_SETCURSEL:
    case TCM_SETCURSEL: {
        LRESULT result = DefSubclassProc(window, message, wParam, lParam);
        if (framed) {
            invalidateFrame(window);
        } else {
            InvalidateRect(window, nullptr, FALSE);
        }
        return result;
    }
    case WM_NCDESTROY:
        RemoveWindowSubclass(window, controlProcedure, skinSubclass);
        RemovePropW(window, framedProp);
        delete control;
        break;
    }
    return DefSubclassProc(window, message, wParam, lParam);
}

LRESULT CALLBACK windowProcedure(HWND window, UINT message, WPARAM wParam, LPARAM lParam, UINT_PTR, DWORD_PTR);

struct FrameWalk {
    HWND parent;
    draw::Painter *painter;
    draw::Colors colors;
};

BOOL CALLBACK paintFrame(HWND child, LPARAM data) {
    auto *walk = reinterpret_cast<FrameWalk *>(data);
    if (GetParent(child) == walk->parent && GetPropW(child, framedProp) && IsWindowVisible(child)) {
        draw::field(*walk->painter, child, frameOf(child), walk->colors);
    }
    return TRUE;
}

LRESULT CALLBACK windowProcedure(HWND window, UINT message, WPARAM wParam, LPARAM lParam, UINT_PTR, DWORD_PTR) {
    auto dc = reinterpret_cast<HDC>(wParam);
    auto control = reinterpret_cast<HWND>(lParam);
    switch (message) {
    case WM_ERASEBKGND: {
        RECT client;
        GetClientRect(window, &client);
        draw::Painter painter(dc, client);
        painter.fill(client, background());
        FrameWalk walk{window, &painter, draw::colors(background())};
        EnumChildWindows(window, paintFrame, reinterpret_cast<LPARAM>(&walk));
        return 1;
    }
    case WM_CTLCOLORSTATIC:
    case WM_CTLCOLORBTN:
    case WM_CTLCOLOREDIT:
    case WM_CTLCOLORLISTBOX: {
        // a disabled or read-only edit asks with WM_CTLCOLORSTATIC and keeps its field
        bool field = message == WM_CTLCOLOREDIT || message == WM_CTLCOLORLISTBOX || isClass(control, L"Edit");
        SetTextColor(dc, IsWindowEnabled(control) ? nt_chrome_pal_text() : nt_chrome_pal_disabled());
        SetBkColor(dc, field ? fieldColor() : background());
        return reinterpret_cast<LRESULT>(field ? fieldBrush() : windowBrush());
    }
    case WM_NCDESTROY:
        RemoveWindowSubclass(window, windowProcedure, skinSubclass);
        break;
    }
    return DefSubclassProc(window, message, wParam, lParam);
}

struct BuddySearch {
    HWND edit;
    bool found;
};

BOOL CALLBACK findBuddy(HWND child, LPARAM data) {
    auto *search = reinterpret_cast<BuddySearch *>(data);
    bool aligned = GetWindowLongW(child, GWL_STYLE) & (UDS_ALIGNLEFT | UDS_ALIGNRIGHT);
    if (aligned && isClass(child, UPDOWN_CLASSW) && reinterpret_cast<HWND>(SendMessageW(child, UDM_GETBUDDY, 0, 0)) == search->edit) {
        search->found = true;
        return FALSE;
    }
    return TRUE;
}

// An aligned up-down sizes its buddy edit to sit beside it, which a framed edit's inset would undo, so such an edit keeps
// its own border; Settings' up-downs are placed beside their fields and drawn (Kind::spin).
bool hasUpDown(HWND edit) {
    BuddySearch search{edit, false};
    EnumChildWindows(GetParent(edit), findBuddy, reinterpret_cast<LPARAM>(&search));
    return search.found;
}

void subclass(HWND child, Kind kind) {
    DWORD_PTR existing = 0;
    if (GetWindowSubclass(child, controlProcedure, skinSubclass, &existing)) return;
    SetWindowSubclass(child, controlProcedure, skinSubclass, reinterpret_cast<DWORD_PTR>(new Control{kind}));
}

// frame drops `child`'s own border for a rounded field drawn by its parent around it, inside its slot.
void frame(HWND child, bool tall) {
    if (GetPropW(child, framedProp)) return;
    LONG style = GetWindowLongW(child, GWL_STYLE), exStyle = GetWindowLongW(child, GWL_EXSTYLE);
    if (!(style & WS_BORDER) && !(exStyle & WS_EX_CLIENTEDGE)) return;
    SetWindowLongW(child, GWL_STYLE, style & ~WS_BORDER);
    SetWindowLongW(child, GWL_EXSTYLE, exStyle & ~WS_EX_CLIENTEDGE);
    SetPropW(child, framedProp, reinterpret_cast<HANDLE>(static_cast<uintptr_t>(tall ? 2 : 1)));
    subclass(child, Kind::framed);
    RECT rect;
    GetWindowRect(child, &rect);
    MapWindowPoints(nullptr, GetParent(child), reinterpret_cast<POINT *>(&rect), 2);
    // moved to its own slot again, which WM_WINDOWPOSCHANGING insets
    SetWindowPos(child, nullptr, rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top,
                 SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
}

BOOL CALLBACK skinChild(HWND child, LPARAM) {
    bool dark = nt_chrome_is_dark();
    const wchar_t *explorer = dark ? L"DarkMode_Explorer" : L"Explorer";
    if (isClass(child, L"ComboBox")) {
        SetWindowTheme(child, dark ? L"DarkMode_CFD" : L"CFD", nullptr);
        LONG style = GetWindowLongW(child, GWL_STYLE);
        if ((style & 0x3) == CBS_DROPDOWNLIST) subclass(child, Kind::combo);
        if ((style & 0x3) == CBS_DROPDOWN) {
            SetWindowLongW(child, GWL_STYLE, style | WS_CLIPCHILDREN);
            subclass(child, Kind::combo);
        }
    } else if (isClass(child, L"Edit")) {
        SetWindowTheme(child, dark ? L"DarkMode_CFD" : L"CFD", nullptr);
        bool multiline = GetWindowLongW(child, GWL_STYLE) & ES_MULTILINE;
        if (!hasUpDown(child)) frame(child, multiline);
    } else if (isClass(child, L"ListBox")) {
        SetWindowTheme(child, explorer, nullptr);
        frame(child, true);
    } else if (isClass(child, WC_TABCONTROLW)) {
        SetWindowTheme(child, explorer, nullptr);
        subclass(child, Kind::navigation);
    } else if (isClass(child, L"Button") && isCheckBox(child)) {
        SetWindowTheme(child, explorer, nullptr);
        subclass(child, Kind::toggle);
    } else if (isClass(child, L"Button") && isPushButton(child)) {
        SetWindowTheme(child, explorer, nullptr);
        subclass(child, Kind::push);
    } else if (isClass(child, UPDOWN_CLASSW) && !(GetWindowLongW(child, GWL_STYLE) & (UDS_ALIGNLEFT | UDS_ALIGNRIGHT))) {
        subclass(child, Kind::spin);
    } else if (!isClass(child, L"Static")) {
        SetWindowTheme(child, explorer, nullptr);
    }
    return TRUE;
}

}  // namespace

extern "C" uintptr_t nt_skin_controls_begin(void) {
    HANDLE context = nt_common_controls_context();
    ULONG_PTR cookie = 0;
    if (context == INVALID_HANDLE_VALUE || !ActivateActCtx(context, &cookie)) return 0;
    // the tab and up-down classes of version 6 are registered by its own InitCommonControlsEx, not the linked one
    static bool registered = [] {
        HMODULE comctl = LoadLibraryW(L"comctl32.dll");
        auto initialize = comctl ? reinterpret_cast<InitCommonControlsExFn>(GetProcAddress(comctl, "InitCommonControlsEx")) : nullptr;
        INITCOMMONCONTROLSEX classes{sizeof(classes), ICC_STANDARD_CLASSES | ICC_TAB_CLASSES | ICC_UPDOWN_CLASS};
        return initialize && initialize(&classes);
    }();
    (void)registered;
    return cookie;
}

extern "C" void nt_skin_controls_end(uintptr_t cookie) {
    if (cookie) DeactivateActCtx(0, cookie);
}

extern "C" void nt_skin_window(void *window) {
    auto hwnd = static_cast<HWND>(window);
    if (!hwnd) return;
    BOOL dark = nt_chrome_is_dark() ? TRUE : FALSE;
    DwmSetWindowAttribute(hwnd, 20 /* DWMWA_USE_IMMERSIVE_DARK_MODE */, &dark, sizeof(dark));
    COLORREF caption = background(), text = nt_chrome_pal_text();
    DwmSetWindowAttribute(hwnd, 35 /* DWMWA_CAPTION_COLOR, Windows 11 */, &caption, sizeof(caption));
    DwmSetWindowAttribute(hwnd, 36 /* DWMWA_TEXT_COLOR, Windows 11 */, &text, sizeof(text));
    SetWindowSubclass(hwnd, windowProcedure, skinSubclass, 0);
    EnumChildWindows(hwnd, skinChild, 0);
    // a High Contrast change, which recolors through here, takes Mica away or gives it back
    RemovePropW(hwnd, micaEdgeProp);
    if (!mica::available()) mica::enable(hwnd, MARGINS{});
    RedrawWindow(hwnd, nullptr, nullptr, RDW_INVALIDATE | RDW_ERASE | RDW_FRAME | RDW_ALLCHILDREN);
}

// see NativeShim.cpp: the shim stays clear of the MSVC STL
#ifdef _YVALS_CORE_H_
#error "NativeShim must not include the MSVC STL"
#endif

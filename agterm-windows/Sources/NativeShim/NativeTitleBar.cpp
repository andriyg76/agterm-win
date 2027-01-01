#include "NativeShim.h"
#include "NativeChrome.h"
#include "NativeDraw.h"

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <commctrl.h>
#include <uxtheme.h>
#include <math.h>
#include <wchar.h>

namespace dashboard {
void paint(HWND window, HDC dc, const RECT &dirty, uint32_t dpi, const nt_dashboard &dashboard);  // NativeDashboard.cpp
}

namespace {

struct Fonts {
    uint32_t dpi = 0;
    HFONT icons = nullptr, caption = nullptr, text = nullptr, detail = nullptr;
};
Fonts fonts;

// an icon font draws grayscale, as Windows' own caption glyphs do: ClearType fringes a thin glyph with color
HFONT font(int pixels, uint32_t dpi, const wchar_t *face, DWORD quality = CLEARTYPE_QUALITY) {
    return CreateFontW(-MulDiv(pixels, static_cast<int>(dpi), 96), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
                       OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, quality, DEFAULT_PITCH, face);
}

// the icon font holds the caption glyphs Windows' own frame draws with
void loadFonts(uint32_t dpi) {
    if (fonts.dpi == dpi) return;
    if (fonts.icons) DeleteObject(fonts.icons);
    if (fonts.caption) DeleteObject(fonts.caption);
    if (fonts.text) DeleteObject(fonts.text);
    if (fonts.detail) DeleteObject(fonts.detail);
    fonts = {dpi, font(16, dpi, draw::iconFace(), ANTIALIASED_QUALITY), font(10, dpi, draw::iconFace(), ANTIALIASED_QUALITY),
             font(13, dpi, L"Segoe UI"), font(11, dpi, L"Segoe UI")};
}

// iconGroup is the RT_GROUP_ICON the app shows, one per AppIconColor (make-icon.py); 1 is the exe's own.
volatile LONG iconGroup = 1;

struct CachedIcon {
    int group;
    int size;
    HICON icon;
};
CachedIcon iconCache[6]{};

// appIcon is the app icon at `size` pixels, where LoadIcon gives the 32 of the system DPI whatever the window's; kept
// per size for the process.
HICON appIcon(int size) {
    int group = iconGroup;
    for (auto &entry : iconCache) {
        if (entry.icon && entry.group == group && entry.size == size) return entry.icon;
    }
    // LoadImage picks the icon's nearest frame; LoadIconWithScaleDown would be finer, but it is only in the comctl32 6 this
    // manifest-less executable does not load by default
    auto icon = static_cast<HICON>(LoadImageW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(group), IMAGE_ICON, size, size, LR_DEFAULTCOLOR));
    if (!icon) return nullptr;
    for (auto &entry : iconCache) {
        if (!entry.icon) {
            entry = {group, size, icon};
            return icon;
        }
    }
    DestroyIcon(iconCache[0].icon);
    iconCache[0] = {group, size, icon};
    return icon;
}

BOOL CALLBACK refreshIcon(HWND window, LPARAM) {
    DWORD process = 0;
    GetWindowThreadProcessId(window, &process);
    if (process == GetCurrentProcessId() && SendMessageW(window, WM_GETICON, ICON_BIG, 0)) {
        nt_window_icons(window);
        // the drawn title bar paints the icon too
        RedrawWindow(window, nullptr, nullptr, RDW_INVALIDATE | RDW_FRAME | RDW_ALLCHILDREN);
    }
    return TRUE;
}

COLORREF fill(const nt_title_button &button) {
    bool close = button.kind == 2;
    if (button.state == 2) return nt_chrome_title_pressed(close);
    if (button.state == 1 || button.state == 4) return nt_chrome_title_hover(close);
    return nt_chrome_title_bg();
}

LRESULT CALLBACK sidebarButtonProc(HWND window, UINT message, WPARAM wParam, LPARAM lParam,
                                   UINT_PTR subclass, DWORD_PTR data) {
    if (message == WM_MOUSEMOVE && !data) {
        SetWindowSubclass(window, sidebarButtonProc, subclass, 1);
        TRACKMOUSEEVENT tracking{sizeof(tracking), TME_LEAVE, window, 0};
        TrackMouseEvent(&tracking);
        InvalidateRect(window, nullptr, FALSE);
    } else if (message == WM_MOUSELEAVE || message == WM_ENABLE) {
        SetWindowSubclass(window, sidebarButtonProc, subclass, 0);
        InvalidateRect(window, nullptr, FALSE);
    } else if (message == WM_NCDESTROY) {
        RemoveWindowSubclass(window, sidebarButtonProc, subclass);
    }
    return DefSubclassProc(window, message, wParam, lParam);
}

}  // namespace

namespace {
COLORREF tagColor(uint32_t light, uint32_t dark) {
    const uint32_t rgb = nt_chrome_is_dark() ? dark : light;
    return RGB((rgb >> 16) & 0xFF, (rgb >> 8) & 0xFF, rgb & 0xFF);
}

double relativeLuminance(COLORREF color) {
    auto linear = [](int channel) {
        double value = channel / 255.0;
        return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4);
    };
    return 0.2126 * linear(GetRValue(color)) + 0.7152 * linear(GetGValue(color)) + 0.0722 * linear(GetBValue(color));
}

// Dark text on every named tint; white only where dark falls under 3:1, as on a dark custom hex.
COLORREF pillText(COLORREF fill) {
    const COLORREF dark = RGB(0x1C, 0x1C, 0x1E);
    return (relativeLuminance(fill) + 0.05) / (relativeLuminance(dark) + 0.05) >= 3 ? dark : RGB(0xFF, 0xFF, 0xFF);
}

// paintMark draws the window's name, beside a dot of its tint or inside a capsule of it. Direct2D draws the round shapes,
// so their edges are smooth where GDI's RoundRect would step; GDI draws the text over them.
void paintMark(HDC memory, int32_t dpi, int32_t height, int32_t left, int32_t right, int32_t parts, COLORREF tint, COLORREF text,
               COLORREF background, const wchar_t *label) {
    auto px = [dpi](int value) { return MulDiv(value, dpi, 96); };
    int start = left + px(10);
    if (right - start <= 0) return;
    const bool named = label && label[0];
    const UINT format = DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS;
    if (parts == 2 && named) {
        const int pad = px(12), pillHeight = px(26), top = (height - pillHeight) / 2;
        SIZE extent{};
        GetTextExtentPoint32W(memory, label, static_cast<int>(wcslen(label)), &extent);
        const int available = right - px(6) - start;
        const RECT pill{start, top, start + (extent.cx + 2 * pad < available ? extent.cx + 2 * pad : available), top + pillHeight};
        {
            draw::Painter painter(memory, RECT{left, 0, right, height});
            painter.fill(RECT{left, 0, right, height}, background);
            painter.round(pill, pillHeight / 2.0f, tint, tint, 0);
        }
        SetTextColor(memory, pillText(tint));
        RECT inside{pill.left + pad, pill.top, pill.right - pad, pill.bottom};
        DrawTextW(memory, label, -1, &inside, format | DT_CENTER);
        return;
    }
    if (parts != 0) {
        const int diameter = px(10), top = (height - diameter) / 2;
        draw::Painter painter(memory, RECT{left, 0, right, height});
        painter.fill(RECT{left, 0, right, height}, background);
        painter.round(RECT{start, top, start + diameter, top + diameter}, diameter / 2.0f, tint, tint, 0);
        start += diameter + px(6);
    }
    if (named && right - start > 0) {
        SetTextColor(memory, text);
        RECT rect{start, 0, right - px(6), height};
        DrawTextW(memory, label, -1, &rect, format | DT_LEFT);
    }
}
}  // namespace

extern "C" void nt_title_bar_paint(void *window, uint32_t dpi, int32_t height, int32_t menu_bottom, int32_t icon_width, int32_t icon_lit,
                                   const uint16_t *text, int32_t title_left, int32_t title_right, const nt_title_button *buttons,
                                   int32_t count, int32_t active, const nt_menu_tab *tabs, int32_t tab_count, int32_t mark_left,
                                   int32_t mark_right, uint32_t mark_light, uint32_t mark_dark, int32_t mark_parts,
                                   const uint16_t *mark_label, int32_t footer_right, int32_t footer_top, int32_t footer_bottom,
                                   const nt_dashboard *dashboard) {
    auto hwnd = static_cast<HWND>(window);
    PAINTSTRUCT paint;
    HDC dc = BeginPaint(hwnd, &paint);
    RECT client;
    GetClientRect(hwnd, &client);
    RECT bar{0, 0, client.right, menu_bottom};
    const COLORREF barBg = nt_chrome_title_bg();
    HBRUSH backgroundBrush = CreateSolidBrush(barBg);

    RECT body{0, menu_bottom, client.right, client.bottom}, below;
    if (dashboard) {
        if (IntersectRect(&below, &paint.rcPaint, &body)) dashboard::paint(hwnd, dc, below, dpi, *dashboard);
    } else {
        int saved = SaveDC(dc);
        ExcludeClipRect(dc, bar.left, bar.top, bar.right, bar.bottom);
        FillRect(dc, &paint.rcPaint, backgroundBrush);
        RestoreDC(dc, saved);
    }
    // the sidebar footer's strip takes its buttons' color, so the row reads as one bar as on macOS
    RECT footer{0, footer_top, footer_right, footer_bottom}, under;
    if (IntersectRect(&under, &paint.rcPaint, &footer)) {
        HBRUSH footerBrush = CreateSolidBrush(nt_frame_footer_bg());
        FillRect(dc, &under, footerBrush);
        DeleteObject(footerBrush);
    }

    RECT dirty;
    if (bar.right > 0 && height > 0 && IntersectRect(&dirty, &paint.rcPaint, &bar)) {
        loadFonts(dpi);
        HDC memory = CreateCompatibleDC(dc);
        HBITMAP bitmap = CreateCompatibleBitmap(dc, bar.right, bar.bottom);
        HGDIOBJ previousBitmap = SelectObject(memory, bitmap);
        HGDIOBJ previousFont = SelectObject(memory, fonts.text);
        FillRect(memory, &bar, backgroundBrush);
        SetBkMode(memory, TRANSPARENT);
        if (icon_width > 0) {
            RECT iconRect{0, 0, icon_width, height};
            if (icon_lit) {
                HBRUSH brush = CreateSolidBrush(nt_chrome_title_hover(0));
                FillRect(memory, &iconRect, brush);
                DeleteObject(brush);
            }
            // about 80% of the 40 DIP bar, larger than the 16 DIP system caption icon
            int iconSize = MulDiv(32, static_cast<int>(dpi), 96);
            HICON icon = appIcon(iconSize);
            if (icon) {
                int x = icon_width > iconSize ? (icon_width - iconSize) / 2 : 0;
                int y = height > iconSize ? (height - iconSize) / 2 : 0;
                DrawIconEx(memory, x, y, icon, iconSize, iconSize, 0, nullptr, DI_NORMAL);
            }
        }
        if (mark_right > mark_left) {
            const COLORREF tint = tagColor(mark_light, mark_dark);
            SelectObject(memory, fonts.text);
            paintMark(memory, static_cast<int32_t>(dpi), height, mark_left, mark_right, mark_parts,
                      active ? tint : draw::mix(tint, barBg, 0.35), active ? nt_chrome_title_text() : nt_chrome_title_glyph(0, 0), barBg,
                      reinterpret_cast<const wchar_t *>(mark_label));
        }
        for (int32_t i = 0; i < count; ++i) {
            const nt_title_button &button = buttons[i];
            RECT rect{button.left, 0, button.right, height};
            if (button.state == 1 || button.state == 2 || button.state == 4) {
                HBRUSH brush = CreateSolidBrush(fill(button));
                FillRect(memory, &rect, brush);
                DeleteObject(brush);
            }
            SelectObject(memory, button.kind == 0 ? fonts.icons : fonts.caption);
            bool lit = button.kind == 2 && button.state != 0;
            SetTextColor(memory, lit ? RGB(0xFF, 0xFF, 0xFF)
                                     : button.state == 3 ? nt_chrome_title_glyph(1, 1)
                                     : button.color != 0xFFFFFFFF ? static_cast<COLORREF>(button.color)
                                                                  : nt_chrome_title_glyph(active, 0));
            if (button.kind == 0) {
                const int side = MulDiv(16, static_cast<int>(dpi), 96);
                const int x = (rect.left + rect.right - side) / 2, y = (rect.top + rect.bottom - side) / 2;
                draw::Painter painter(memory, rect);
                if (painter.symbol(button.glyph, RECT{x, y, x + side, y + side}, GetTextColor(memory), fill(button))) continue;
            }
            wchar_t character = static_cast<wchar_t>(button.glyph);
            DrawTextW(memory, &character, 1, &rect, DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX);
        }
        for (int32_t i = 0; i < tab_count; ++i) {
            const nt_menu_tab &tab = tabs[i];
            if (tab.right <= tab.left) continue;
            RECT rect{tab.left, 0, tab.right, height};
            if (tab.lit) {
                HBRUSH brush = CreateSolidBrush(nt_chrome_title_hover(0));
                FillRect(memory, &rect, brush);
                DeleteObject(brush);
            }
            SelectObject(memory, fonts.text);
            SetTextColor(memory, tab.lit ? nt_chrome_title_text() : nt_chrome_title_glyph(active, 0));
            if (tab.label)
                DrawTextW(memory, reinterpret_cast<const wchar_t *>(tab.label), -1, &rect,
                          DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX | DT_END_ELLIPSIS);
        }
        if (title_right > title_left && text) {
            // a line feed starts the Normal toolbar's second line, the folder or context, smaller and dimmed below the title
            const wchar_t *title = reinterpret_cast<const wchar_t *>(text);
            const wchar_t *feed = wcschr(title, L'\n');
            const int titleLength = feed ? static_cast<int>(feed - title) : -1;
            const UINT format = DT_LEFT | DT_SINGLELINE | DT_END_ELLIPSIS | DT_NOPREFIX;
            SelectObject(memory, fonts.text);
            SetTextColor(memory, active ? nt_chrome_title_text() : nt_chrome_title_glyph(0, 0));
            if (feed) {
                const int middle = height / 2 + MulDiv(1, static_cast<int>(dpi), 96);
                RECT first{title_left, 0, title_right, middle};
                DrawTextW(memory, title, titleLength, &first, format | DT_BOTTOM);
                SelectObject(memory, fonts.detail);
                SetTextColor(memory, nt_chrome_title_glyph(0, 0));
                RECT second{title_left, middle, title_right, height};
                // a folder keeps its last component, as Explorer's address does
                const UINT cut = wcschr(feed + 1, L'\\') ? DT_PATH_ELLIPSIS : DT_END_ELLIPSIS;
                DrawTextW(memory, feed + 1, -1, &second, (format & ~DT_END_ELLIPSIS) | DT_TOP | cut);
            } else {
                RECT rect{title_left, 0, title_right, height};
                DrawTextW(memory, title, titleLength, &rect, format | DT_VCENTER);
            }
        }
        BitBlt(dc, dirty.left, dirty.top, dirty.right - dirty.left, dirty.bottom - dirty.top, memory, dirty.left, dirty.top, SRCCOPY);
        SelectObject(memory, previousFont);
        SelectObject(memory, previousBitmap);
        DeleteObject(bitmap);
        DeleteDC(memory);
    }
    DeleteObject(backgroundBrush);
    EndPaint(hwnd, &paint);
}

extern "C" void *nt_tooltip_create(void *parent) {
    INITCOMMONCONTROLSEX controls{sizeof(controls), ICC_WIN95_CLASSES};
    InitCommonControlsEx(&controls);
    HWND tip = CreateWindowExW(WS_EX_TOPMOST, TOOLTIPS_CLASSW, nullptr, WS_POPUP | TTS_ALWAYSTIP | TTS_NOPREFIX, CW_USEDEFAULT,
                               CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT, static_cast<HWND>(parent), nullptr,
                               GetModuleHandleW(nullptr), nullptr);
    if (tip) SetWindowTheme(tip, L"DarkMode_Explorer", nullptr);
    return tip;
}

extern "C" void nt_sidebar_button_track(void *window) {
    SetWindowSubclass(static_cast<HWND>(window), sidebarButtonProc, 1, 0);
}

extern "C" void nt_sidebar_button_paint(intptr_t notification, uint32_t dpi, uint16_t glyph, int32_t checked) {
    const auto &item = *reinterpret_cast<const DRAWITEMSTRUCT *>(notification);
    const bool disabled = (item.itemState & ODS_DISABLED) != 0;
    const bool pressed = (item.itemState & ODS_SELECTED) != 0;
    DWORD_PTR hovered = 0;
    GetWindowSubclass(item.hwndItem, sidebarButtonProc, 1, &hovered);
    // a checked button keeps its glyph readable: the accent fill once hid a glyph drawn in the same light text color
    const bool lit = (!disabled && (pressed || hovered)) || checked;
    const auto color = lit ? nt_frame_footer_highlight() : nt_frame_footer_bg();
    // High Contrast's accent is its highlight, which a checked button is also filled with
    const COLORREF accent = nt_frame_footer_selected() == color ? nt_frame_footer_sel_text() : nt_frame_footer_selected();
    // as on a Mac, the view toggles on the right rest dimmer than the new buttons on the left
    const bool toggle = glyph == 0xF0E2 || glyph == 0xE7C1 || glyph == 0xEB4B;
    const COLORREF ink = disabled ? nt_frame_footer_dim() : checked ? accent
                       : toggle && !lit ? draw::mix(nt_frame_footer_bg(), nt_frame_footer_text(), 0.6) : nt_frame_footer_text();
    RECT rect = item.rcItem;
    bool drawn = false;
    {
        draw::Painter painter(item.hDC, item.rcItem);
        painter.fill(item.rcItem, nt_frame_footer_bg());
        if (lit) painter.round(item.rcItem, static_cast<float>(MulDiv(4, static_cast<int>(dpi), 96)), color, 0, 0);
        const int side = MulDiv(16, static_cast<int>(dpi), 96);
        const int x = (rect.left + rect.right - side) / 2, y = (rect.top + rect.bottom - side) / 2;
        drawn = painter.symbol(glyph, RECT{x, y, x + side, y + side}, ink, lit ? color : nt_frame_footer_bg());
    }

    loadFonts(dpi);
    int saved = SaveDC(item.hDC);
    SelectObject(item.hDC, fonts.icons);
    SetBkMode(item.hDC, TRANSPARENT);
    SetTextColor(item.hDC, ink);
    const wchar_t character = static_cast<wchar_t>(glyph);
    if (!drawn) DrawTextW(item.hDC, &character, 1, &rect, DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX);
    if (item.itemState & ODS_FOCUS) DrawFocusRect(item.hDC, &rect);
    RestoreDC(item.hDC, saved);
}

extern "C" void nt_tooltip_for_control(void *tip, void *parent, void *control, const uint16_t *text) {
    if (!tip || !control) return;
    TTTOOLINFOW info{};
    info.cbSize = TTTOOLINFOW_V2_SIZE;
    info.hwnd = static_cast<HWND>(parent);
    info.uId = reinterpret_cast<UINT_PTR>(control);
    const auto window = static_cast<HWND>(tip);
    const auto arg = reinterpret_cast<LPARAM>(&info);
    const bool known = SendMessageW(window, TTM_GETTOOLINFOW, 0, arg) != 0;
    info.uFlags = TTF_IDISHWND | TTF_SUBCLASS;
    info.lpszText = const_cast<wchar_t *>(reinterpret_cast<const wchar_t *>(text));
    SendMessageW(window, known ? TTM_UPDATETIPTEXTW : TTM_ADDTOOLW, 0, arg);
}

// The V2 size is what both comctl32 5 and 6 accept; the full struct's lpReserved makes version 5 refuse the tool.
extern "C" void nt_tooltip_set(void *tip, void *parent, uintptr_t id, int32_t left, int32_t top, int32_t right, int32_t bottom,
                               const uint16_t *text) {
    if (!tip) return;
    TTTOOLINFOW info{};
    info.cbSize = TTTOOLINFOW_V2_SIZE;
    info.hwnd = static_cast<HWND>(parent);
    info.uId = id;
    bool known = SendMessageW(static_cast<HWND>(tip), TTM_GETTOOLINFOW, 0, reinterpret_cast<LPARAM>(&info)) != 0;
    if (!text || !*text) {
        if (known) SendMessageW(static_cast<HWND>(tip), TTM_DELTOOLW, 0, reinterpret_cast<LPARAM>(&info));
        return;
    }
    // a known tool is moved and retitled in place: removing and adding it again re-hooks the parent, which this runs
    // under while the parent is handling a relayed mouse message
    info.uFlags = TTF_SUBCLASS;
    info.rect = {left, top, right, bottom};
    info.lpszText = const_cast<wchar_t *>(reinterpret_cast<const wchar_t *>(text));
    if (known) {
        SendMessageW(static_cast<HWND>(tip), TTM_NEWTOOLRECTW, 0, reinterpret_cast<LPARAM>(&info));
        SendMessageW(static_cast<HWND>(tip), TTM_UPDATETIPTEXTW, 0, reinterpret_cast<LPARAM>(&info));
    } else {
        SendMessageW(static_cast<HWND>(tip), TTM_ADDTOOLW, 0, reinterpret_cast<LPARAM>(&info));
    }
}

HICON nt_app_icon(int size) { return appIcon(size); }

int32_t nt_app_icon_group(void) { return iconGroup; }

extern "C" void nt_set_app_icon(int32_t group) {
    if (group == iconGroup) return;
    InterlockedExchange(&iconGroup, group);
    // every window showing an icon takes the new one before the old group's handles are freed under it
    EnumWindows(refreshIcon, 0);
    for (auto &entry : iconCache) {
        if (entry.icon && entry.group != group) {
            DestroyIcon(entry.icon);
            entry = {};
        }
    }
}

extern "C" void nt_window_icons(void *window) {
    auto hwnd = static_cast<HWND>(window);
    if (!hwnd) return;
    UINT dpi = GetDpiForWindow(hwnd);
    // the window owns neither: appIcon keeps them for the process
    if (HICON big = appIcon(GetSystemMetricsForDpi(SM_CXICON, dpi))) SendMessageW(hwnd, WM_SETICON, ICON_BIG, reinterpret_cast<LPARAM>(big));
    if (HICON little = appIcon(GetSystemMetricsForDpi(SM_CXSMICON, dpi))) SendMessageW(hwnd, WM_SETICON, ICON_SMALL, reinterpret_cast<LPARAM>(little));
}

extern "C" int32_t nt_title_bar_text_width(uint32_t dpi, const uint16_t *text) {
    if (!text || !*text) return 0;
    loadFonts(dpi);
    HDC dc = GetDC(nullptr);
    HGDIOBJ previous = SelectObject(dc, fonts.text);
    SIZE size{};
    GetTextExtentPoint32W(dc, reinterpret_cast<const wchar_t *>(text), lstrlenW(reinterpret_cast<const wchar_t *>(text)), &size);
    SelectObject(dc, previous);
    ReleaseDC(nullptr, dc);
    return size.cx;
}

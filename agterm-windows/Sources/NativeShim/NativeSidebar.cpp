// The sidebar drawn from SidebarLayout (#720): a plain child window that paints the entries Swift laid out, scrolls them by
// pixels and reports clicks by entry. Layout, hits and clipping are Swift's; this file only draws and forwards input.
#include "NativeShim.h"
#include "NativeChrome.h"
#include "NativeDraw.h"

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <windowsx.h>
#include <commctrl.h>
#include <uxtheme.h>

#include <string.h>
#include <wchar.h>

#pragma comment(lib, "uxtheme")

namespace {

constexpr int runBold = 1, runItalic = 2, runCode = 4, runDim = 8, runColored = 16, runSymbol = 32;
constexpr int tintIcon = 1, tintName = 2;
constexpr int iconFilled = 1, iconDim = 2;

// Entry is one NtSidebarEntry copied, its texts owned.
struct Entry {
    NtSidebarEntry source;
    wchar_t *title;
    wchar_t *info;
    wchar_t glyph[8];
    uint32_t *runs;
};

struct Sidebar {
    HWND window;
    UINT dpi;
    Entry *entries = nullptr;
    int count = 0;
    double contentHeight = 0;  // 96-DPI units
    double offset = 0;         // 96-DPI units scrolled from the top
    double fontSize = 13, infoSize = 11.5;
    int blinkLevel = 0;
    double target = 0;  // where a wheel glide is heading, 96-DPI units
    bool gliding = false;
    HWND edit = nullptr;  // a rename's field over the entry's name
    HFONT editFont = nullptr;
    HBRUSH editBrush = nullptr;
};

const UINT_PTR glideTimer = 1;
const UINT_PTR editSubclass = 0x720E;
// endEditMessage ends a rename from the sidebar's own queue: the field cannot destroy itself while it handles a key or
// its focus change. wParam 1 keeps the text, lParam is the field it was posted for.
const UINT endEditMessage = WM_USER + 1;

Sidebar *of(HWND window) { return reinterpret_cast<Sidebar *>(GetWindowLongPtrW(window, GWLP_USERDATA)); }

wchar_t *copy(const uint16_t *text) {
    size_t length = 0;
    if (text) while (text[length]) ++length;
    auto *out = new wchar_t[length + 1];
    if (length) memcpy(out, text, length * sizeof(wchar_t));
    out[length] = 0;
    return out;
}

void release(Sidebar *sidebar) {
    for (int index = 0; index < sidebar->count; ++index) {
        delete[] sidebar->entries[index].title;
        delete[] sidebar->entries[index].info;
        delete[] sidebar->entries[index].runs;
    }
    delete[] sidebar->entries;
    sidebar->entries = nullptr;
    sidebar->count = 0;
}

double px(const Sidebar *sidebar, double units) { return units * sidebar->dpi / 96.0; }

RECT pixels(const Sidebar *sidebar, const double rect[4]) {
    const double top = rect[1] - sidebar->offset;
    return RECT{static_cast<LONG>(px(sidebar, rect[0]) + 0.5), static_cast<LONG>(px(sidebar, top) + 0.5),
                static_cast<LONG>(px(sidebar, rect[0] + rect[2]) + 0.5), static_cast<LONG>(px(sidebar, top + rect[3]) + 0.5)};
}

bool has(const double rect[4]) { return rect[2] > 0 && rect[3] > 0; }

COLORREF colorOf(uint32_t rgb) { return RGB((rgb >> 16) & 0xFF, (rgb >> 8) & 0xFF, rgb & 0xFF); }

COLORREF blend(COLORREF from, COLORREF to, int level) {
    auto mix = [level](int a, int b) { return a + (b - a) * level / 255; };
    return RGB(mix(GetRValue(from), GetRValue(to)), mix(GetGValue(from), GetGValue(to)), mix(GetBValue(from), GetBValue(to)));
}

// textFormat is Segoe UI `size` units high on one line, trimmed with an ellipsis; the few sizes the sidebar draws are kept
IDWriteTextFormat *textFormat(float size) {
    static struct {
        float size;
        IDWriteTextFormat *format;
    } cache[6];
    static int next = 0;
    for (const auto &kept : cache) {
        if (kept.format && kept.size == size) return kept.format;
    }
    IDWriteFactory *writer = draw::writer();
    IDWriteTextFormat *format = nullptr;
    if (!writer || FAILED(writer->CreateTextFormat(L"Segoe UI", nullptr, DWRITE_FONT_WEIGHT_NORMAL, DWRITE_FONT_STYLE_NORMAL,
                                                   DWRITE_FONT_STRETCH_NORMAL, size, L"", &format))) {
        return nullptr;
    }
    format->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
    IDWriteInlineObject *ellipsis = nullptr;
    if (SUCCEEDED(writer->CreateEllipsisTrimmingSign(format, &ellipsis))) {
        const DWRITE_TRIMMING trimming{DWRITE_TRIMMING_GRANULARITY_CHARACTER, 0, 0};
        format->SetTrimming(&trimming, ellipsis);
        ellipsis->Release();
    }
    auto &slot = cache[next++ % 6];
    if (slot.format) slot.format->Release();
    slot = {size, format};
    return format;
}

// styleRuns gives each run its weight, slant and family; with `painter`, its color too
void styleRuns(IDWriteTextLayout *layout, const uint32_t *runs, int count, draw::Painter *painter, bool selected,
               COLORREF foreground, COLORREF behind) {
    const bool dark = nt_chrome_is_dark();
    UINT32 at = 0;
    for (int index = 0; runs && index < count; ++index) {
        const uint32_t *words = runs + index * 4;
        const DWRITE_TEXT_RANGE range{at, words[0]};
        at += words[0];
        const int flags = static_cast<int>(words[1]);
        if (flags & runBold) layout->SetFontWeight(DWRITE_FONT_WEIGHT_SEMI_BOLD, range);
        if (flags & runItalic) layout->SetFontStyle(DWRITE_FONT_STYLE_ITALIC, range);
        if (flags & runCode) layout->SetFontFamilyName(L"Cascadia Mono", range);
        if (flags & runSymbol) layout->SetFontFamilyName(L"Segoe UI Symbol", range);
        if (!painter) continue;
        const bool dim = flags & runDim;
        const COLORREF tint = colorOf(dark ? words[3] : words[2]);
        const COLORREF color = flags & runColored ? (dim ? draw::mix(behind, tint, 0.55) : tint)
                                                  : draw::mix(behind, foreground, selected ? (dim ? 0.6 : 0.85) : (dim ? 0.38 : 0.62));
        if (IUnknown *brush = painter->brush(color)) layout->SetDrawingEffect(brush, range);
    }
}

IDWriteTextLayout *makeLayout(const wchar_t *text, float size, float width) {
    IDWriteTextFormat *format = textFormat(size);
    IDWriteTextLayout *layout = nullptr;
    if (!format || FAILED(draw::writer()->CreateTextLayout(text, static_cast<UINT32>(wcslen(text)), format, width > 0 ? width : 0,
                                                          1e4f, &layout))) {
        return nullptr;
    }
    return layout;
}

void drawChevron(HWND window, HDC dc, const RECT &at, bool open, COLORREF color) {
    const wchar_t chevron = open ? 0xE70D : 0xE76C;  // ChevronDown, ChevronRight
    const auto oldFont = SelectObject(dc, draw::glyphs(window, 10));
    SetTextColor(dc, color);
    RECT box = at;
    DrawTextW(dc, &chevron, 1, &box, DT_SINGLELINE | DT_CENTER | DT_VCENTER | DT_NOPREFIX | DT_NOCLIP);
    SelectObject(dc, oldFont);
}

void drawIcon(HWND window, HDC dc, const RECT &at, const NtSidebarEntry &entry, COLORREF text, COLORREF behind) {
    const COLORREF tint = colorOf(nt_chrome_is_dark() ? entry.tint_dark : entry.tint_light);
    const COLORREF color = entry.icon_style & iconDim ? nt_chrome_sb_dim() : entry.tint_parts & tintIcon ? tint : text;
    if (entry.icon_style & iconFilled) {
        const int pad = draw::scaled(window, 3);
        const RECT backing{at.left - pad, at.top - pad, at.right + pad, at.bottom + pad};
        draw::Painter painter(dc, backing);
        painter.fill(backing, behind);
        painter.round(backing, static_cast<float>(draw::scaled(window, 4)), draw::mix(behind, color, 0.3), 0, 0);
        behind = draw::mix(behind, color, 0.3);
    }
    {
        draw::Painter painter(dc, at);
        if (painter.symbol(entry.icon_code, at, color, behind)) return;
    }
    const wchar_t icon = static_cast<wchar_t>(entry.icon_code);
    const auto oldFont = SelectObject(dc, draw::glyphs(window, 14));
    SetTextColor(dc, color);
    RECT box = at;
    DrawTextW(dc, &icon, 1, &box, DT_SINGLELINE | DT_CENTER | DT_VCENTER | DT_NOPREFIX | DT_NOCLIP);
    SelectObject(dc, oldFont);
}

HFONT symbolFont(UINT dpi) {
    static HFONT font = nullptr;
    static UINT fontDpi = 0;
    if (!font || fontDpi != dpi) {
        if (font) DeleteObject(font);
        font = CreateFontW(-MulDiv(9, static_cast<int>(dpi), 72), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
                           OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, L"Segoe UI Symbol");
        fontDpi = dpi;
    }
    return font;
}

void fillRect(HDC dc, const RECT &rect, COLORREF color) {
    if (IsRectEmpty(&rect)) return;
    HBRUSH brush = CreateSolidBrush(color);
    FillRect(dc, &rect, brush);
    DeleteObject(brush);
}

// drawProgress paints a session's 2 unit bar as a Mac's SidebarProgressBar: the accent while running, red for an error,
// amber for a pause, the whole track without a percent, and a 30% segment in the middle while indeterminate.
void drawProgress(HDC dc, const RECT &track, const NtSidebarEntry &entry) {
    fillRect(dc, track, RGB(0x3B, 0x3D, 0x47));
    const bool dark = nt_chrome_is_dark();
    const COLORREF color = entry.progress_state == 2 ? (dark ? RGB(0xFF, 0x45, 0x3A) : RGB(0xFF, 0x3B, 0x30))
                         : entry.progress_state == 4 ? (dark ? RGB(0xFF, 0x9F, 0x0A) : RGB(0xFF, 0x95, 0x00))
                         : nt_chrome_accent();
    const int width = track.right - track.left;
    RECT bar = track;
    if (entry.progress_state == 3) {
        const int segment = width * 3 / 10;
        bar.left = track.left + (width - segment) / 2;
        bar.right = bar.left + segment;
    } else {
        bar.right = track.left + width * (entry.progress_percent < 0 ? 100 : entry.progress_percent) / 100;
    }
    fillRect(dc, bar, color);
}

// drawStatus draws the status as the Mac's symbol, a shape without one as its character
void drawStatus(Sidebar *sidebar, HDC dc, const Entry &entry, COLORREF behind) {
    const NtSidebarEntry &source = entry.source;
    const COLORREF color = source.flags & NT_SIDEBAR_BLINK ? blend(colorOf(source.glyph_rgb), behind, sidebar->blinkLevel)
                                                          : colorOf(source.glyph_rgb);
    RECT at = pixels(sidebar, source.glyph);
    if (!entry.glyph[1]) {
        // the layout's statusSide square
        const int side = MulDiv(18, static_cast<int>(sidebar->dpi), 96), middle = (at.top + at.bottom) / 2;
        const RECT square{at.right - side, middle - side / 2, at.right, middle - side / 2 + side};
        draw::Painter painter(dc, square);
        if (painter.symbol(entry.glyph[0], square, color, behind)) return;
    }
    SetTextColor(dc, color);
    const auto oldFont = SelectObject(dc, symbolFont(sidebar->dpi));
    DrawTextW(dc, entry.glyph, -1, &at, DT_SINGLELINE | DT_CENTER | DT_VCENTER | DT_NOPREFIX | DT_NOCLIP);
    SelectObject(dc, oldFont);
}

void paintEntry(Sidebar *sidebar, HDC dc, const Entry &entry, int clientWidth) {
    const NtSidebarEntry &source = entry.source;
    const bool selected = source.flags & NT_SIDEBAR_SELECTED;
    const bool marked = source.flags & NT_SIDEBAR_MARKED;
    const bool ended = source.flags & NT_SIDEBAR_ENDED;
    RECT row = pixels(sidebar, source.frame);
    row.right = clientWidth;
    const COLORREF behind = selected || marked ? nt_chrome_sb_highlight() : nt_chrome_sb_bg();
    if (selected || marked) {
        // a Mac's selection: a rounded plate inset from the sidebar's edges
        const int inset = MulDiv(8, static_cast<int>(sidebar->dpi), 96), gap = MulDiv(1, static_cast<int>(sidebar->dpi), 96);
        const RECT plate{row.left + inset, row.top + gap, row.right - inset, row.bottom - gap};
        draw::Painter painter(dc, row);
        // the keyboard's place while the sidebar has focus: the plate ringed in the accent
        const bool ring = selected && GetFocus() == sidebar->window;
        painter.round(plate, static_cast<float>(MulDiv(6, static_cast<int>(sidebar->dpi), 96)), behind, nt_chrome_accent(),
                      ring ? static_cast<float>(MulDiv(2, static_cast<int>(sidebar->dpi), 96)) : 0);
    }
    const COLORREF text = ended ? nt_chrome_sb_dim() : selected ? nt_chrome_sel_text() : nt_chrome_sb_text();
    SetBkMode(dc, TRANSPARENT);
    if (has(source.chevron)) drawChevron(sidebar->window, dc, pixels(sidebar, source.chevron), source.flags & NT_SIDEBAR_EXPANDED,
                                         nt_chrome_sb_dim());
    if (has(source.icon) && source.icon_code) drawIcon(sidebar->window, dc, pixels(sidebar, source.icon), source, text, behind);
    if (has(source.glyph) && entry.glyph[0]) drawStatus(sidebar, dc, entry, behind);
    const COLORREF tint = colorOf(nt_chrome_is_dark() ? source.tint_dark : source.tint_light);
    const COLORREF titleColor = source.tint_parts & tintName ? tint : text;
    const RECT name = pixels(sidebar, source.name);
    const float scale = sidebar->dpi / 96.0f;
    if (draw::writer()) {
        draw::Painter painter(dc, row);
        if (IDWriteTextLayout *layout = makeLayout(entry.title, static_cast<float>(sidebar->fontSize) * scale,
                                                   static_cast<float>(name.right - name.left))) {
            DWRITE_TEXT_METRICS metrics{};
            layout->GetMetrics(&metrics);
            painter.text(layout, static_cast<float>(name.left), (name.top + name.bottom) / 2.0f - metrics.height / 2, titleColor);
            layout->Release();
        }
        if (entry.info[0] && has(source.info)) {
            const RECT info = pixels(sidebar, source.info);
            if (IDWriteTextLayout *layout = makeLayout(entry.info, static_cast<float>(sidebar->infoSize) * scale,
                                                       static_cast<float>(info.right - info.left))) {
                const COLORREF foreground = selected ? nt_chrome_sel_text() : nt_chrome_sb_text();
                styleRuns(layout, entry.runs, source.run_count, &painter, selected, foreground, behind);
                painter.text(layout, static_cast<float>(info.left), static_cast<float>(info.top),
                             draw::mix(behind, foreground, selected ? 0.85 : 0.62));
                layout->Release();
            }
        }
    }
    if (has(source.progress) && source.progress_state) drawProgress(dc, pixels(sidebar, source.progress), source);
}

void paint(Sidebar *sidebar) {
    PAINTSTRUCT paint{};
    HDC target = BeginPaint(sidebar->window, &paint);
    RECT client{};
    GetClientRect(sidebar->window, &client);
    HDC dc = CreateCompatibleDC(target);
    HBITMAP bitmap = CreateCompatibleBitmap(target, client.right > 0 ? client.right : 1, client.bottom > 0 ? client.bottom : 1);
    const auto oldBitmap = SelectObject(dc, bitmap);
    fillRect(dc, client, nt_chrome_sb_bg());
    const double top = sidebar->offset, bottom = sidebar->offset + client.bottom * 96.0 / sidebar->dpi;
    for (int index = 0; index < sidebar->count; ++index) {
        const double *frame = sidebar->entries[index].source.frame;
        if (frame[1] + frame[3] < top) continue;
        if (frame[1] > bottom) break;
        paintEntry(sidebar, dc, sidebar->entries[index], client.right);
    }
    BitBlt(target, paint.rcPaint.left, paint.rcPaint.top, paint.rcPaint.right - paint.rcPaint.left,
           paint.rcPaint.bottom - paint.rcPaint.top, dc, paint.rcPaint.left, paint.rcPaint.top, SRCCOPY);
    SelectObject(dc, oldBitmap);
    DeleteObject(bitmap);
    DeleteDC(dc);
    EndPaint(sidebar->window, &paint);
}

void endEdit(Sidebar *sidebar, bool keep) {
    HWND edit = sidebar->edit;
    if (!edit) return;
    sidebar->edit = nullptr;
    wchar_t text[512]{};
    if (keep) GetWindowTextW(edit, text, 512);
    if (GetFocus() == edit) SetFocus(sidebar->window);
    DestroyWindow(edit);
    DeleteObject(sidebar->editFont);
    DeleteObject(sidebar->editBrush);
    sidebar->editFont = nullptr;
    sidebar->editBrush = nullptr;
    SendMessageW(GetParent(sidebar->window), NT_SIDEBAR_EDITED, keep ? 1 : 0, reinterpret_cast<LPARAM>(text));
}

LRESULT CALLBACK editProcedure(HWND edit, UINT message, WPARAM wParam, LPARAM lParam, UINT_PTR, DWORD_PTR data) {
    auto *sidebar = reinterpret_cast<Sidebar *>(data);
    switch (message) {
    case WM_GETDLGCODE:
        return DefSubclassProc(edit, message, wParam, lParam) | DLGC_WANTALLKEYS;
    case WM_KEYDOWN:
        if (wParam == VK_RETURN || wParam == VK_ESCAPE) {
            PostMessageW(sidebar->window, endEditMessage, wParam == VK_RETURN, reinterpret_cast<LPARAM>(edit));
            return 0;
        }
        break;
    case WM_CHAR:
        if (wParam == L'\r' || wParam == 27) return 0;  // no beep
        break;
    case WM_KILLFOCUS:
        PostMessageW(sidebar->window, endEditMessage, 1, reinterpret_cast<LPARAM>(edit));
        break;
    case WM_NCDESTROY:
        RemoveWindowSubclass(edit, editProcedure, editSubclass);
        break;
    }
    return DefSubclassProc(edit, message, wParam, lParam);
}

double viewport(const Sidebar *sidebar) {
    RECT client{};
    GetClientRect(sidebar->window, &client);
    return client.bottom * 96.0 / sidebar->dpi;
}

void updateScrollBar(Sidebar *sidebar) {
    const double view = viewport(sidebar);
    const double most = sidebar->contentHeight > view ? sidebar->contentHeight - view : 0;
    if (sidebar->offset > most) sidebar->offset = most;
    if (sidebar->offset < 0) sidebar->offset = 0;
    SCROLLINFO info{sizeof(info)};
    info.fMask = SIF_RANGE | SIF_PAGE | SIF_POS | SIF_DISABLENOSCROLL;
    info.nMin = 0;
    info.nMax = static_cast<int>(px(sidebar, sidebar->contentHeight));
    info.nPage = static_cast<UINT>(px(sidebar, view)) + 1;
    info.nPos = static_cast<int>(px(sidebar, sidebar->offset));
    SetScrollInfo(sidebar->window, SB_VERT, &info, TRUE);
    ShowScrollBar(sidebar->window, SB_VERT, sidebar->contentHeight > view);
}

void scrollTo(Sidebar *sidebar, double offset) {
    const double before = sidebar->offset;
    // the field would stay where the name was, as a TreeView's does not
    if (offset != before) endEdit(sidebar, true);
    sidebar->offset = offset;
    updateScrollBar(sidebar);
    if (sidebar->offset != before) {
        InvalidateRect(sidebar->window, nullptr, FALSE);
        SendMessageW(GetParent(sidebar->window), NT_SIDEBAR_SCROLLED, 0, 0);
    }
}

double clamped(const Sidebar *sidebar, double offset) {
    const double most = sidebar->contentHeight - viewport(sidebar);
    return offset > most ? (most > 0 ? most : 0) : offset < 0 ? 0 : offset;
}

void stopGlide(Sidebar *sidebar) {
    if (sidebar->gliding) KillTimer(sidebar->window, glideTimer);
    sidebar->gliding = false;
}

void glideTo(Sidebar *sidebar, double offset, bool animated) {
    sidebar->target = clamped(sidebar, offset);
    if (!animated || !nt_animations_enabled()) {
        stopGlide(sidebar);
        scrollTo(sidebar, sidebar->target);
        return;
    }
    if (!sidebar->gliding) SetTimer(sidebar->window, glideTimer, 15, nullptr);
    sidebar->gliding = true;
}

LRESULT CALLBACK procedure(HWND window, UINT message, WPARAM wParam, LPARAM lParam) {
    Sidebar *sidebar = of(window);
    if (!sidebar) return DefWindowProcW(window, message, wParam, lParam);
    switch (message) {
    case WM_PAINT:
        paint(sidebar);
        return 0;
    case WM_ERASEBKGND:
        return 1;
    case WM_SIZE:
        updateScrollBar(sidebar);
        return 0;
    case WM_MOUSEWHEEL: {
        UINT lines = 3;
        SystemParametersInfoW(SPI_GETWHEELSCROLLLINES, 0, &lines, 0);
        // a line is a plain entry's height; a precision touchpad's small deltas move by pixels
        const double line = sidebar->fontSize + 15;
        const double from = sidebar->gliding ? sidebar->target : sidebar->offset;
        glideTo(sidebar, from - GET_WHEEL_DELTA_WPARAM(wParam) / 120.0 * lines * line, true);
        return 0;
    }
    case WM_TIMER:
        if (wParam == glideTimer) {
            const double left = sidebar->target - sidebar->offset;
            // a third of the way each frame: about 120 ms to settle, faster when the wheel keeps turning
            if (left > -0.5 && left < 0.5) {
                stopGlide(sidebar);
                scrollTo(sidebar, sidebar->target);
            } else {
                scrollTo(sidebar, sidebar->offset + left / 3);
            }
            return 0;
        }
        break;
    case WM_GETDLGCODE:
        return DLGC_WANTARROWS | DLGC_WANTCHARS | DLGC_WANTALLKEYS;
    case WM_KEYDOWN:
    case WM_SYSKEYDOWN:
        if (message == WM_SYSKEYDOWN) break;
        SendMessageW(GetParent(window), NT_SIDEBAR_KEY, wParam, 0);
        return 0;
    case WM_CHAR:
        SendMessageW(GetParent(window), NT_SIDEBAR_CHAR, wParam, 0);
        return 0;
    case WM_SETFOCUS:
    case WM_KILLFOCUS:
        InvalidateRect(window, nullptr, FALSE);
        return 0;
    case WM_VSCROLL: {
        SCROLLINFO info{sizeof(info)};
        info.fMask = SIF_ALL;
        GetScrollInfo(window, SB_VERT, &info);
        double offset = sidebar->offset;
        const double line = sidebar->fontSize + 15, page = viewport(sidebar);
        switch (LOWORD(wParam)) {
        case SB_LINEUP: offset -= line; break;
        case SB_LINEDOWN: offset += line; break;
        case SB_PAGEUP: offset -= page; break;
        case SB_PAGEDOWN: offset += page; break;
        case SB_THUMBTRACK:
        case SB_THUMBPOSITION: offset = info.nTrackPos * 96.0 / sidebar->dpi; break;
        case SB_ENDSCROLL: return 0;
        case SB_TOP: offset = 0; break;
        case SB_BOTTOM: offset = sidebar->contentHeight; break;
        default: break;
        }
        stopGlide(sidebar);
        scrollTo(sidebar, offset);
        return 0;
    }
    case WM_RBUTTONUP:
        // DefWindowProc turns it into WM_CONTEXTMENU, which reaches the parent as the keyboard's menu key does; the
        // keyboard stays where it was, as on the TreeView
        break;
    case endEditMessage:
        if (reinterpret_cast<HWND>(lParam) == sidebar->edit) endEdit(sidebar, wParam != 0);
        return 0;
    case WM_CTLCOLOREDIT: {
        HDC dc = reinterpret_cast<HDC>(wParam);
        SetTextColor(dc, nt_chrome_sb_text());
        SetBkColor(dc, nt_chrome_sb_highlight());
        return reinterpret_cast<LRESULT>(sidebar->editBrush);
    }
    case WM_LBUTTONDOWN:
    case WM_LBUTTONDBLCLK: {
        SetFocus(window);
        // the point in 96-DPI content units; Swift's layout finds the entry and part
        NtSidebarPoint point{GET_X_LPARAM(lParam) * 96.0 / sidebar->dpi, GET_Y_LPARAM(lParam) * 96.0 / sidebar->dpi + sidebar->offset,
                             message == WM_LBUTTONDBLCLK ? 2 : 1,
                             (GetKeyState(VK_CONTROL) < 0 ? 1 : 0) | (GetKeyState(VK_SHIFT) < 0 ? 2 : 0)};
        SendMessageW(GetParent(window), NT_SIDEBAR_CLICK, 0, reinterpret_cast<LPARAM>(&point));
        return 0;
    }
    case WM_NCDESTROY:
        endEdit(sidebar, false);
        release(sidebar);
        delete sidebar;
        SetWindowLongPtrW(window, GWLP_USERDATA, 0);
        return 0;
    default:
        return DefWindowProcW(window, message, wParam, lParam);
    }
}

}  // namespace

extern "C" void *nt_sidebar_create(void *parent, uint32_t dpi) {
    WNDCLASSEXW windowClass{sizeof(windowClass)};
    windowClass.style = CS_DBLCLKS;
    windowClass.lpfnWndProc = procedure;
    windowClass.hInstance = GetModuleHandleW(nullptr);
    windowClass.hCursor = LoadCursorW(nullptr, MAKEINTRESOURCEW(32512));  // IDC_ARROW, which is narrow without UNICODE
    windowClass.lpszClassName = L"agterm-sidebar";
    RegisterClassExW(&windowClass);
    HWND window = CreateWindowExW(0, L"agterm-sidebar", L"", WS_CHILD | WS_VSCROLL | WS_CLIPSIBLINGS | WS_CLIPCHILDREN, 0, 0, 10, 10,
                                  static_cast<HWND>(parent), nullptr, GetModuleHandleW(nullptr), nullptr);
    if (!window) return nullptr;
    auto *sidebar = new Sidebar;
    sidebar->window = window;
    sidebar->dpi = dpi;
    SetWindowLongPtrW(window, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(sidebar));
    SetWindowTheme(window, nt_chrome_is_dark() ? L"DarkMode_Explorer" : L"Explorer", nullptr);
    return window;
}

extern "C" void nt_sidebar_set_dpi(void *view, uint32_t dpi) {
    Sidebar *sidebar = of(static_cast<HWND>(view));
    if (!sidebar) return;
    endEdit(sidebar, true);
    sidebar->dpi = dpi;
    updateScrollBar(sidebar);
    InvalidateRect(sidebar->window, nullptr, FALSE);
}

extern "C" void nt_sidebar_set(void *view, const NtSidebarEntry *entries, int32_t count, double content_height, double font_size,
                               double info_size, double offset) {
    Sidebar *sidebar = of(static_cast<HWND>(view));
    if (!sidebar) return;
    release(sidebar);
    sidebar->entries = count > 0 ? new Entry[count] : nullptr;
    for (int index = 0; index < count; ++index) {
        Entry &entry = sidebar->entries[index];
        entry.source = entries[index];
        entry.title = copy(entries[index].title);
        entry.info = copy(entries[index].info_text);
        entry.glyph[0] = 0;
        if (entries[index].glyph_text) wcsncpy_s(entry.glyph, reinterpret_cast<const wchar_t *>(entries[index].glyph_text), _TRUNCATE);
        const int runs = entries[index].run_count > 0 ? entries[index].run_count : 0;
        entry.runs = runs ? new uint32_t[runs * 4] : nullptr;
        if (runs) memcpy(entry.runs, entries[index].runs, runs * 4 * sizeof(uint32_t));
        entry.source.title = entry.source.info_text = entry.source.glyph_text = nullptr;
        entry.source.runs = nullptr;
    }
    sidebar->count = count;
    sidebar->contentHeight = content_height;
    sidebar->fontSize = font_size;
    sidebar->infoSize = info_size;
    // a re-layout keeps a glide heading where it was going, not where the view stood
    if (sidebar->gliding) sidebar->target = clamped(sidebar, sidebar->target);
    else sidebar->offset = offset;
    updateScrollBar(sidebar);
    InvalidateRect(sidebar->window, nullptr, FALSE);
}

extern "C" double nt_sidebar_offset(void *view) {
    Sidebar *sidebar = of(static_cast<HWND>(view));
    return sidebar ? sidebar->offset : 0;
}

extern "C" double nt_sidebar_viewport(void *view) {
    Sidebar *sidebar = of(static_cast<HWND>(view));
    return sidebar ? viewport(sidebar) : 0;
}

extern "C" void nt_sidebar_blink(void *view, int32_t level) {
    Sidebar *sidebar = of(static_cast<HWND>(view));
    if (!sidebar) return;
    sidebar->blinkLevel = level;
    InvalidateRect(sidebar->window, nullptr, FALSE);
}

extern "C" void nt_sidebar_measure(const uint16_t *text, double size, const uint32_t *runs, int32_t run_count, double *width,
                                   double *line_height) {
    *width = 0;
    *line_height = size * 1.33;
    if (!draw::writer()) return;
    const wchar_t *chars = text ? reinterpret_cast<const wchar_t *>(text) : L"";
    IDWriteTextFormat *format = textFormat(static_cast<float>(size));
    IDWriteTextLayout *layout = nullptr;
    if (!format || FAILED(draw::writer()->CreateTextLayout(chars, static_cast<UINT32>(wcslen(chars)), format, 1e6f, 1e4f, &layout))) return;
    styleRuns(layout, runs, run_count, nullptr, false, 0, 0);
    DWRITE_TEXT_METRICS metrics{};
    layout->GetMetrics(&metrics);
    *width = metrics.widthIncludingTrailingWhitespace;
    DWRITE_LINE_METRICS line{};
    UINT32 lines = 0;
    *line_height = SUCCEEDED(layout->GetLineMetrics(&line, 1, &lines)) && lines ? line.height : metrics.height;
    layout->Release();
}

extern "C" void nt_sidebar_scroll_to(void *view, double offset, int32_t animated) {
    if (Sidebar *sidebar = of(static_cast<HWND>(view))) glideTo(sidebar, offset, animated != 0);
}

extern "C" void nt_sidebar_focus(void *view) {
    if (view) SetFocus(static_cast<HWND>(view));
}

extern "C" int32_t nt_sidebar_has_focus(void *view) { return view && GetFocus() == static_cast<HWND>(view); }

extern "C" void nt_sidebar_edit(void *view, const double name[4], const uint16_t *text) {
    Sidebar *sidebar = of(static_cast<HWND>(view));
    if (!sidebar) return;
    endEdit(sidebar, true);
    RECT client{};
    GetClientRect(sidebar->window, &client);
    const int pad = static_cast<int>(px(sidebar, 3));
    const double top = name[1] - sidebar->offset, middle = top + name[3] / 2, height = sidebar->fontSize + 10;
    const int left = static_cast<int>(px(sidebar, name[0])) - pad;
    const int right = client.right - static_cast<int>(px(sidebar, 10));
    const int y = static_cast<int>(px(sidebar, middle - height / 2));
    HWND edit = CreateWindowExW(0, L"EDIT", reinterpret_cast<const wchar_t *>(text), WS_CHILD | WS_BORDER | ES_AUTOHSCROLL, left, y,
                                right > left ? right - left : 1, static_cast<int>(px(sidebar, height)), sidebar->window, nullptr,
                                GetModuleHandleW(nullptr), nullptr);
    if (!edit) return;
    sidebar->edit = edit;
    sidebar->editFont = CreateFontW(-static_cast<int>(px(sidebar, sidebar->fontSize) + 0.5), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE,
                                    DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH,
                                    L"Segoe UI");
    sidebar->editBrush = CreateSolidBrush(nt_chrome_sb_highlight());
    SendMessageW(edit, WM_SETFONT, reinterpret_cast<WPARAM>(sidebar->editFont), FALSE);
    SendMessageW(edit, EM_SETMARGINS, EC_LEFTMARGIN | EC_RIGHTMARGIN, MAKELPARAM(pad, pad));
    SetWindowSubclass(edit, editProcedure, editSubclass, reinterpret_cast<DWORD_PTR>(sidebar));
    SendMessageW(edit, EM_SETSEL, 0, -1);
    ShowWindow(edit, SW_SHOW);
    SetFocus(edit);
}

extern "C" int32_t nt_sidebar_editing(void *view) {
    Sidebar *sidebar = of(static_cast<HWND>(view));
    return sidebar && sidebar->edit;
}

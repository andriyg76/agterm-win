// The sidebar drawn from SidebarLayout (#720): a plain child window that paints the entries Swift laid out, scrolls them by
// pixels and reports clicks by entry. Layout, hits and clipping are Swift's; this file only draws and forwards input.
#include "NativeShim.h"
#include "NativeChrome.h"
#include "NativeStrings.h"
#include "NativeDraw.h"

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <windowsx.h>
#include <commctrl.h>
#include <uxtheme.h>
#include <uiautomation.h>

#include <string.h>
#include <wchar.h>
#include <stdlib.h>

#pragma comment(lib, "uxtheme")

namespace {

constexpr int runBold = 1, runItalic = 2, runCode = 4, runDim = 8, runColored = 16, runSymbol = 32;
constexpr int tintIcon = 1, tintName = 2;
constexpr int iconFilled = 1, iconDim = 2, iconTwin = 4, iconBold = 8, iconSlash = 16;

// Entry is one NtSidebarEntry copied, its texts owned.
struct Entry {
    NtSidebarEntry source;
    wchar_t *title;
    wchar_t *info;
    wchar_t *tip;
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
    int progressPhase = -1;  // the indeterminate segment's place along its slide in thousandths, -1 held in the middle
    double target = 0;  // where a wheel glide is heading, 96-DPI units
    bool gliding = false;
    // a press that may become a drag, in client pixels; a drag the parent accepted, and what it shows
    bool pressed = false, dragging = false;
    POINT press{}, dragPoint{};
    NtSidebarDrag drop{};
    int scroll = 0;  // -1 or 1 while a drag holds the pointer by an edge
    HWND tip = nullptr;
    int tipEntry = -2;
    int hover = -1;  // the entry under the pointer, which shows its "+"
    bool leaveTracked = false;
    wchar_t tipText[1024]{};
    IRawElementProviderFragment *automation = nullptr;  // UI Automation's root, made when a client first asks
    HWND edit = nullptr;  // a rename's field over the entry's name
    HFONT editFont = nullptr;
    HBRUSH editBrush = nullptr;
};

const UINT_PTR glideTimer = 1, dragScrollTimer = 2;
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
        delete[] sidebar->entries[index].tip;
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
    const bool cloud = entry.icon_code == 0xE753;
    {
        draw::Painter painter(dc, at);
        if (cloud ? painter.cloud(at, color, behind, entry.icon_style & iconTwin, entry.icon_style & iconFilled,
                                  entry.icon_style & iconBold, entry.icon_style & iconSlash)
                  : painter.symbol(entry.icon_code, at, color, behind)) {
            return;
        }
    }
    const wchar_t icon = static_cast<wchar_t>(entry.icon_code);
    SetTextColor(dc, color);
    const auto oldFont = SelectObject(dc, draw::glyphs(window, 14));
    if (cloud && (entry.icon_style & iconTwin)) {
        // without Direct2D the twin is the glyph twice, the back copy smaller, up and to the right
        RECT back = at;
        OffsetRect(&back, draw::scaled(window, 4), -draw::scaled(window, 2));
        HFONT backFont = draw::glyphs(window, 10), frontFont = draw::glyphs(window, 14);
        SelectObject(dc, backFont);
        DrawTextW(dc, &icon, 1, &back, DT_SINGLELINE | DT_CENTER | DT_VCENTER | DT_NOPREFIX | DT_NOCLIP);
        SelectObject(dc, frontFont);
    }
    RECT box = at;
    if (cloud && (entry.icon_style & iconTwin)) OffsetRect(&box, -draw::scaled(window, 1), draw::scaled(window, 1));
    DrawTextW(dc, &icon, 1, &box, DT_SINGLELINE | DT_CENTER | DT_VCENTER | DT_NOPREFIX | DT_NOCLIP);
    SelectObject(dc, oldFont);
    if (cloud && (entry.icon_style & iconSlash)) {
        HPEN pen = CreatePen(PS_SOLID, draw::scaled(window, 1), color);
        const HGDIOBJ oldPen = SelectObject(dc, pen);
        const int inset = draw::scaled(window, 2);
        MoveToEx(dc, at.left + inset, at.top + inset, nullptr);
        LineTo(dc, at.right - inset, at.bottom - inset);
        SelectObject(dc, oldPen);
        DeleteObject(pen);
    }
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
void drawProgress(HDC dc, const RECT &track, const NtSidebarEntry &entry, int phase) {
    fillRect(dc, track, RGB(0x3B, 0x3D, 0x47));
    const bool dark = nt_chrome_is_dark();
    const COLORREF color = entry.progress_state == 2 ? (dark ? RGB(0xFF, 0x45, 0x3A) : RGB(0xFF, 0x3B, 0x30))
                         : entry.progress_state == 4 ? (dark ? RGB(0xFF, 0x9F, 0x0A) : RGB(0xFF, 0x95, 0x00))
                         : nt_chrome_accent();
    const int width = track.right - track.left;
    RECT bar = track;
    if (entry.progress_state == 3) {
        const int segment = width * 3 / 10;
        bar.left = phase < 0 ? track.left + (width - segment) / 2 : track.left - segment + (width + segment) * phase / 1000;
        bar.right = bar.left + segment;
        IntersectRect(&bar, &bar, &track);
    } else {
        bar.right = track.left + width * (entry.progress_percent < 0 ? 100 : entry.progress_percent) / 100;
    }
    fillRect(dc, bar, color);
}

// statusSquare is the layout's statusSide square at the right of the glyph's rect `at`, where the symbol is drawn.
RECT statusSquare(const Sidebar *sidebar, const RECT &at) {
    const int side = MulDiv(18, static_cast<int>(sidebar->dpi), 96), middle = (at.top + at.bottom) / 2;
    return RECT{at.right - side, middle - side / 2, at.right, middle - side / 2 + side};
}

// glyphBounds holds whatever drawStatus may draw for an entry, with a margin for antialiasing and an unclipped character.
RECT glyphBounds(const Sidebar *sidebar, const NtSidebarEntry &source) {
    RECT at = pixels(sidebar, source.glyph);
    const RECT square = statusSquare(sidebar, at);
    UnionRect(&at, &at, &square);
    const int margin = MulDiv(2, static_cast<int>(sidebar->dpi), 96);
    InflateRect(&at, margin, margin);
    return at;
}

// drawStatus draws the status as the Mac's symbol, a shape without one as its character
void drawStatus(Sidebar *sidebar, HDC dc, const Entry &entry, COLORREF behind) {
    const NtSidebarEntry &source = entry.source;
    const COLORREF color = source.flags & NT_SIDEBAR_BLINK ? blend(colorOf(source.glyph_rgb), behind, sidebar->blinkLevel)
                                                          : colorOf(source.glyph_rgb);
    RECT at = pixels(sidebar, source.glyph);
    if (!entry.glyph[1]) {
        const RECT square = statusSquare(sidebar, at);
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
            if (source.name_weight > 0) {
                layout->SetFontWeight(static_cast<DWRITE_FONT_WEIGHT>(source.name_weight),
                                      DWRITE_TEXT_RANGE{0, static_cast<UINT32>(wcslen(entry.title))});
            }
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
    if (has(source.progress) && source.progress_state) drawProgress(dc, pixels(sidebar, source.progress), source, sidebar->progressPhase);
    if (has(source.add) && sidebar->hover >= 0 && sidebar->hover < sidebar->count && &sidebar->entries[sidebar->hover] == &entry) {
        // over whatever the row drew at its trailing edge, as a Mac's hover button sits over the row
        RECT at = pixels(sidebar, source.add);
        fillRect(dc, at, behind);
        const wchar_t plus = 0xE710;  // Add
        const auto oldFont = SelectObject(dc, draw::glyphs(sidebar->window, 10));
        SetTextColor(dc, text);
        DrawTextW(dc, &plus, 1, &at, DT_SINGLELINE | DT_CENTER | DT_VCENTER | DT_NOPREFIX | DT_NOCLIP);
        SelectObject(dc, oldFont);
    }
}

// setHover repaints the entries the pointer left and entered, for the "+" only a hovered entry shows.
void setHover(Sidebar *sidebar, int index) {
    if (index == sidebar->hover) return;
    const int changed[] = {sidebar->hover, index};
    for (const int entry : changed) {
        if (entry < 0 || entry >= sidebar->count || !has(sidebar->entries[entry].source.add)) continue;
        RECT at = pixels(sidebar, sidebar->entries[entry].source.add);
        InvalidateRect(sidebar->window, &at, FALSE);
    }
    sidebar->hover = index;
}

// paintDrop shows where a drag would land: a ring on the entry it would go into, or a line where it would be put.
void paintDrop(Sidebar *sidebar, HDC dc, const RECT &client) {
    const NtSidebarDrag &drop = sidebar->drop;
    const int inset = static_cast<int>(px(sidebar, 8)), thick = static_cast<int>(px(sidebar, 2));
    draw::Painter painter(dc, client);
    if (drop.ring >= 0 && drop.ring < sidebar->count) {
        RECT row = pixels(sidebar, sidebar->entries[drop.ring].source.frame);
        const RECT plate{row.left + inset, row.top + 1, client.right - inset, row.bottom - 1};
        painter.ring(plate, static_cast<float>(px(sidebar, 6)), nt_chrome_accent(), static_cast<float>(thick));
    } else if (drop.line_y >= 0) {
        const int y = static_cast<int>(px(sidebar, drop.line_y - sidebar->offset));
        fillRect(dc, RECT{static_cast<int>(px(sidebar, drop.line_x)), y - thick / 2, client.right - inset, y - thick / 2 + thick},
                 nt_chrome_accent());
    }
}

nt_sidebar_painted_fn paintObserver = nullptr;

void paint(Sidebar *sidebar) {
    LARGE_INTEGER began{};
    if (paintObserver) QueryPerformanceCounter(&began);
    PAINTSTRUCT paint{};
    HDC target = BeginPaint(sidebar->window, &paint);
    RECT client{};
    GetClientRect(sidebar->window, &client);
    HDC dc = CreateCompatibleDC(target);
    HBITMAP bitmap = CreateCompatibleBitmap(target, client.right > 0 ? client.right : 1, client.bottom > 0 ? client.bottom : 1);
    const auto oldBitmap = SelectObject(dc, bitmap);
    // only what was invalidated is drawn and copied: a blinking glyph invalidates its own square 20 times a second (#902)
    fillRect(dc, paint.rcPaint, nt_chrome_sb_bg());
    const double top = sidebar->offset, bottom = sidebar->offset + client.bottom * 96.0 / sidebar->dpi;
    for (int index = 0; index < sidebar->count; ++index) {
        const NtSidebarEntry &source = sidebar->entries[index].source;
        const double *frame = source.frame;
        if (frame[1] + frame[3] < top) continue;
        if (frame[1] > bottom) break;
        RECT bounds = pixels(sidebar, frame);
        bounds.left = 0;
        bounds.right = client.right;
        if (has(source.glyph)) {
            const RECT glyph = glyphBounds(sidebar, source);
            UnionRect(&bounds, &bounds, &glyph);
        }
        // the update region, not rcPaint: rcPaint spans every row between two blinking glyphs far apart
        if (!RectVisible(target, &bounds)) continue;
        paintEntry(sidebar, dc, sidebar->entries[index], client.right);
    }
    if (sidebar->dragging) paintDrop(sidebar, dc, client);
    BitBlt(target, paint.rcPaint.left, paint.rcPaint.top, paint.rcPaint.right - paint.rcPaint.left,
           paint.rcPaint.bottom - paint.rcPaint.top, dc, paint.rcPaint.left, paint.rcPaint.top, SRCCOPY);
    SelectObject(dc, oldBitmap);
    DeleteObject(bitmap);
    DeleteDC(dc);
    EndPaint(sidebar->window, &paint);
    if (paintObserver) {
        LARGE_INTEGER ended{}, frequency{};
        QueryPerformanceCounter(&ended);
        QueryPerformanceFrequency(&frequency);
        paintObserver(static_cast<uint64_t>((ended.QuadPart - began.QuadPart) * 1000000000.0 / frequency.QuadPart));
    }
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
    // no SIF_DISABLENOSCROLL: it sets WS_VSCROLL without a frame change, after which ShowScrollBar takes the bar for shown
    // and the client never gives it room, so it never appears (#829)
    info.fMask = SIF_RANGE | SIF_PAGE | SIF_POS;
    info.nMin = 0;
    info.nMax = static_cast<int>(px(sidebar, sidebar->contentHeight));
    info.nPage = static_cast<UINT>(px(sidebar, view)) + 1;
    info.nPos = static_cast<int>(px(sidebar, sidebar->offset));
    SetScrollInfo(sidebar->window, SB_VERT, &info, TRUE);
    ShowScrollBar(sidebar->window, SB_VERT, sidebar->contentHeight > view);
}

void retip(Sidebar *sidebar);

void scrollTo(Sidebar *sidebar, double offset) {
    const double before = sidebar->offset;
    // the field would stay where the name was, as a TreeView's does not
    if (offset != before) endEdit(sidebar, true);
    sidebar->offset = offset;
    updateScrollBar(sidebar);
    if (sidebar->offset != before) {
        InvalidateRect(sidebar->window, nullptr, FALSE);
        retip(sidebar);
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

// contentPoint is `point` in 96-DPI content units, with a mouse message's MK_ keys as NtSidebarPoint's
// UI Automation: the drawn sidebar answers as a tree of tree items, as the TreeView did, so a screen reader reads it and
// the integration cases find its entries. An entry's provider holds its tag and looks the entry up on each call, so one
// from before a re-layout follows its entry or reports it gone.
int indexOfTag(const Sidebar *sidebar, int64_t tag) {
    for (int index = 0; index < sidebar->count; ++index) {
        if (sidebar->entries[index].source.tag == tag) return index;
    }
    return -1;
}

int parentOf(const Sidebar *sidebar, int index) {
    const int depth = sidebar->entries[index].source.depth;
    for (int at = index - 1; at >= 0; --at) {
        if (sidebar->entries[at].source.depth < depth) return at;
    }
    return -1;
}

// siblingOf is the next (step 1) or previous (step -1) entry at `index`'s depth under the same parent, -1 when none.
int siblingOf(const Sidebar *sidebar, int index, int step) {
    const int depth = sidebar->entries[index].source.depth;
    for (int at = index + step; at >= 0 && at < sidebar->count; at += step) {
        const int other = sidebar->entries[at].source.depth;
        if (other < depth) return -1;
        if (other == depth) return at;
    }
    return -1;
}

int lastChildOf(const Sidebar *sidebar, int index) {
    int last = -1;
    const int depth = index < 0 ? -1 : sidebar->entries[index].source.depth;
    for (int at = index + 1; at < sidebar->count; ++at) {
        const int other = sidebar->entries[at].source.depth;
        if (other <= depth) break;
        if (other == depth + 1) last = at;
    }
    return last;
}

RECT screenRect(const Sidebar *sidebar, int index) {
    RECT client{};
    GetClientRect(sidebar->window, &client);
    RECT rect = pixels(sidebar, sidebar->entries[index].source.frame);
    rect.right = client.right;
    MapWindowPoints(sidebar->window, nullptr, reinterpret_cast<POINT *>(&rect), 2);
    return rect;
}

void sendEntryClick(Sidebar *sidebar, int index, int32_t kind) {
    const double *name = sidebar->entries[index].source.name;
    NtSidebarPoint point{name[0] + 1, name[1] + name[3] / 2, kind, 0};
    SendMessageW(GetParent(sidebar->window), NT_SIDEBAR_CLICK, 0, reinterpret_cast<LPARAM>(&point));
}

VARIANT bstr(const wchar_t *text) {
    VARIANT value;
    VariantInit(&value);
    value.vt = VT_BSTR;
    value.bstrVal = SysAllocString(text ? text : L"");
    return value;
}

VARIANT boolean(bool on) {
    VARIANT value;
    VariantInit(&value);
    value.vt = VT_BOOL;
    value.boolVal = on ? VARIANT_TRUE : VARIANT_FALSE;
    return value;
}

VARIANT integer(int number) {
    VARIANT value;
    VariantInit(&value);
    value.vt = VT_I4;
    value.lVal = number;
    return value;
}

class RootProvider;
IRawElementProviderFragment *entryProvider(HWND window, int64_t tag);
IRawElementProviderFragment *rootOf(Sidebar *sidebar);

class EntryProvider final : public IRawElementProviderSimple, public IRawElementProviderFragment, public ISelectionItemProvider,
                      public IExpandCollapseProvider, public IScrollItemProvider {
public:
    EntryProvider(HWND window, int64_t tag) : window(window), tag(tag) {}

    ULONG STDMETHODCALLTYPE AddRef() override { return InterlockedIncrement(&references); }
    ULONG STDMETHODCALLTYPE Release() override {
        const LONG left = InterlockedDecrement(&references);
        if (!left) delete this;
        return left;
    }
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void **out) override {
        if (id == __uuidof(IUnknown) || id == __uuidof(IRawElementProviderSimple)) *out = static_cast<IRawElementProviderSimple *>(this);
        else if (id == __uuidof(IRawElementProviderFragment)) *out = static_cast<IRawElementProviderFragment *>(this);
        else if (id == __uuidof(ISelectionItemProvider)) *out = static_cast<ISelectionItemProvider *>(this);
        else if (id == __uuidof(IExpandCollapseProvider)) *out = static_cast<IExpandCollapseProvider *>(this);
        else if (id == __uuidof(IScrollItemProvider)) *out = static_cast<IScrollItemProvider *>(this);
        else { *out = nullptr; return E_NOINTERFACE; }
        AddRef();
        return S_OK;
    }

    // IRawElementProviderSimple
    HRESULT STDMETHODCALLTYPE get_ProviderOptions(ProviderOptions *options) override {
        *options = static_cast<ProviderOptions>(ProviderOptions_ServerSideProvider | ProviderOptions_UseComThreading);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetPatternProvider(PATTERNID pattern, IUnknown **out) override {
        *out = nullptr;
        Sidebar *sidebar = nullptr;
        const int index = find(&sidebar);
        if (index < 0) return UIA_E_ELEMENTNOTAVAILABLE;
        const bool parent = sidebar->entries[index].source.flags & NT_SIDEBAR_PARENT;
        if (pattern == UIA_SelectionItemPatternId) *out = static_cast<ISelectionItemProvider *>(this);
        else if (pattern == UIA_ScrollItemPatternId) *out = static_cast<IScrollItemProvider *>(this);
        else if (pattern == UIA_ExpandCollapsePatternId && parent) *out = static_cast<IExpandCollapseProvider *>(this);
        if (*out) AddRef();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetPropertyValue(PROPERTYID property, VARIANT *value) override {
        VariantInit(value);
        Sidebar *sidebar = nullptr;
        const int index = find(&sidebar);
        if (index < 0) return UIA_E_ELEMENTNOTAVAILABLE;
        const Entry &entry = sidebar->entries[index];
        switch (property) {
        case UIA_ControlTypePropertyId: *value = integer(UIA_TreeItemControlTypeId); break;
        case UIA_NamePropertyId: *value = bstr(entry.title); break;
        case UIA_HelpTextPropertyId: if (entry.info && entry.info[0]) *value = bstr(entry.info); break;
        case UIA_ItemStatusPropertyId: if (entry.glyph[0]) *value = bstr(entry.glyph); break;
        case UIA_IsKeyboardFocusablePropertyId: *value = boolean(true); break;
        case UIA_HasKeyboardFocusPropertyId:
            *value = boolean(GetFocus() == window && (entry.source.flags & NT_SIDEBAR_SELECTED));
            break;
        case UIA_IsOffscreenPropertyId: {
            const double top = entry.source.frame[1] - sidebar->offset;
            *value = boolean(top + entry.source.frame[3] <= 0 || top >= viewport(sidebar));
            break;
        }
        default: break;
        }
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_HostRawElementProvider(IRawElementProviderSimple **out) override {
        *out = nullptr;
        return S_OK;
    }

    // IRawElementProviderFragment
    HRESULT STDMETHODCALLTYPE Navigate(NavigateDirection direction, IRawElementProviderFragment **out) override {
        *out = nullptr;
        Sidebar *sidebar = nullptr;
        const int index = find(&sidebar);
        if (index < 0) return UIA_E_ELEMENTNOTAVAILABLE;
        int to = -1;
        switch (direction) {
        case NavigateDirection_Parent:
            to = parentOf(sidebar, index);
            if (to < 0) { *out = rootOf(sidebar); return S_OK; }
            break;
        case NavigateDirection_NextSibling: to = siblingOf(sidebar, index, 1); break;
        case NavigateDirection_PreviousSibling: to = siblingOf(sidebar, index, -1); break;
        case NavigateDirection_FirstChild:
            if (index + 1 < sidebar->count && sidebar->entries[index + 1].source.depth > sidebar->entries[index].source.depth) to = index + 1;
            break;
        case NavigateDirection_LastChild: to = lastChildOf(sidebar, index); break;
        default: break;
        }
        if (to >= 0) *out = entryProvider(window, sidebar->entries[to].source.tag);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetRuntimeId(SAFEARRAY **out) override {
        const int id[] = {UiaAppendRuntimeId, static_cast<int>(tag & 0xFFFFFFFF), static_cast<int>(tag >> 32)};
        *out = SafeArrayCreateVector(VT_I4, 0, 3);
        if (!*out) return E_OUTOFMEMORY;
        for (LONG at = 0; at < 3; ++at) SafeArrayPutElement(*out, &at, const_cast<int *>(&id[at]));
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_BoundingRectangle(UiaRect *out) override {
        *out = UiaRect{};
        Sidebar *sidebar = nullptr;
        const int index = find(&sidebar);
        if (index < 0) return UIA_E_ELEMENTNOTAVAILABLE;
        const RECT rect = screenRect(sidebar, index);
        *out = UiaRect{static_cast<double>(rect.left), static_cast<double>(rect.top), static_cast<double>(rect.right - rect.left),
                       static_cast<double>(rect.bottom - rect.top)};
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetEmbeddedFragmentRoots(SAFEARRAY **out) override {
        *out = nullptr;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE SetFocus() override {
        Sidebar *sidebar = nullptr;
        if (find(&sidebar) < 0) return UIA_E_ELEMENTNOTAVAILABLE;
        ::SetFocus(window);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_FragmentRoot(IRawElementProviderFragmentRoot **out) override;

    // ISelectionItemProvider
    HRESULT STDMETHODCALLTYPE Select() override {
        Sidebar *sidebar = nullptr;
        const int index = find(&sidebar);
        if (index < 0) return UIA_E_ELEMENTNOTAVAILABLE;
        sendEntryClick(sidebar, index, 1);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE AddToSelection() override { return UIA_E_INVALIDOPERATION; }
    HRESULT STDMETHODCALLTYPE RemoveFromSelection() override { return UIA_E_INVALIDOPERATION; }
    HRESULT STDMETHODCALLTYPE get_IsSelected(BOOL *out) override {
        Sidebar *sidebar = nullptr;
        const int index = find(&sidebar);
        if (index < 0) return UIA_E_ELEMENTNOTAVAILABLE;
        *out = (sidebar->entries[index].source.flags & NT_SIDEBAR_SELECTED) != 0;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_SelectionContainer(IRawElementProviderSimple **out) override {
        *out = nullptr;
        Sidebar *sidebar = nullptr;
        if (find(&sidebar) < 0) return UIA_E_ELEMENTNOTAVAILABLE;
        IRawElementProviderFragment *root = rootOf(sidebar);
        HRESULT result = root->QueryInterface(__uuidof(IRawElementProviderSimple), reinterpret_cast<void **>(out));
        root->Release();
        return result;
    }

    // IExpandCollapseProvider: a double click folds or unfolds an entry with entries under it
    HRESULT STDMETHODCALLTYPE Expand() override { return fold(true); }
    HRESULT STDMETHODCALLTYPE Collapse() override { return fold(false); }
    HRESULT STDMETHODCALLTYPE get_ExpandCollapseState(ExpandCollapseState *out) override {
        Sidebar *sidebar = nullptr;
        const int index = find(&sidebar);
        if (index < 0) return UIA_E_ELEMENTNOTAVAILABLE;
        const int32_t flags = sidebar->entries[index].source.flags;
        *out = !(flags & NT_SIDEBAR_PARENT) ? ExpandCollapseState_LeafNode
               : flags & NT_SIDEBAR_EXPANDED ? ExpandCollapseState_Expanded : ExpandCollapseState_Collapsed;
        return S_OK;
    }

    // IScrollItemProvider
    HRESULT STDMETHODCALLTYPE ScrollIntoView() override {
        Sidebar *sidebar = nullptr;
        const int index = find(&sidebar);
        if (index < 0) return UIA_E_ELEMENTNOTAVAILABLE;
        const double *frame = sidebar->entries[index].source.frame, view = viewport(sidebar);
        double offset = sidebar->offset;
        if (frame[1] < offset) offset = frame[1];
        else if (frame[1] + frame[3] > offset + view) offset = frame[1] + frame[3] - view;
        stopGlide(sidebar);
        scrollTo(sidebar, clamped(sidebar, offset));
        return S_OK;
    }

private:
    int find(Sidebar **sidebar) const {
        *sidebar = IsWindow(window) ? of(window) : nullptr;
        return *sidebar ? indexOfTag(*sidebar, tag) : -1;
    }
    HRESULT fold(bool open) {
        Sidebar *sidebar = nullptr;
        const int index = find(&sidebar);
        if (index < 0) return UIA_E_ELEMENTNOTAVAILABLE;
        const int32_t flags = sidebar->entries[index].source.flags;
        if (!(flags & NT_SIDEBAR_PARENT)) return UIA_E_INVALIDOPERATION;
        if (((flags & NT_SIDEBAR_EXPANDED) != 0) != open) sendEntryClick(sidebar, index, 2);
        return S_OK;
    }

    LONG references = 1;
    HWND window;
    int64_t tag;
};

class RootProvider final : public IRawElementProviderSimple, public IRawElementProviderFragment, public IRawElementProviderFragmentRoot,
                     public ISelectionProvider {
public:
    explicit RootProvider(HWND window) : window(window) {}

    ULONG STDMETHODCALLTYPE AddRef() override { return InterlockedIncrement(&references); }
    ULONG STDMETHODCALLTYPE Release() override {
        const LONG left = InterlockedDecrement(&references);
        if (!left) delete this;
        return left;
    }
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void **out) override {
        if (id == __uuidof(IUnknown) || id == __uuidof(IRawElementProviderSimple)) *out = static_cast<IRawElementProviderSimple *>(this);
        else if (id == __uuidof(IRawElementProviderFragment)) *out = static_cast<IRawElementProviderFragment *>(this);
        else if (id == __uuidof(IRawElementProviderFragmentRoot)) *out = static_cast<IRawElementProviderFragmentRoot *>(this);
        else if (id == __uuidof(ISelectionProvider)) *out = static_cast<ISelectionProvider *>(this);
        else { *out = nullptr; return E_NOINTERFACE; }
        AddRef();
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE get_ProviderOptions(ProviderOptions *options) override {
        *options = static_cast<ProviderOptions>(ProviderOptions_ServerSideProvider | ProviderOptions_UseComThreading);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetPatternProvider(PATTERNID pattern, IUnknown **out) override {
        *out = pattern == UIA_SelectionPatternId ? static_cast<ISelectionProvider *>(this) : nullptr;
        if (*out) AddRef();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetPropertyValue(PROPERTYID property, VARIANT *value) override {
        VariantInit(value);
        switch (property) {
        case UIA_ControlTypePropertyId: *value = integer(UIA_TreeControlTypeId); break;
        case UIA_NamePropertyId: *value = bstr(nt::text("shim.sidebar.sessions", L"Sessions")); break;
        case UIA_AutomationIdPropertyId: *value = bstr(L"agterm-sidebar"); break;
        case UIA_IsKeyboardFocusablePropertyId: *value = boolean(true); break;
        case UIA_HasKeyboardFocusPropertyId: *value = boolean(::GetFocus() == window); break;
        default: break;
        }
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_HostRawElementProvider(IRawElementProviderSimple **out) override {
        return UiaHostProviderFromHwnd(window, out);
    }

    HRESULT STDMETHODCALLTYPE Navigate(NavigateDirection direction, IRawElementProviderFragment **out) override {
        *out = nullptr;
        Sidebar *sidebar = IsWindow(window) ? of(window) : nullptr;
        if (!sidebar || !sidebar->count) return S_OK;
        if (direction == NavigateDirection_FirstChild) *out = entryProvider(window, sidebar->entries[0].source.tag);
        else if (direction == NavigateDirection_LastChild) {
            const int last = lastChildOf(sidebar, -1);
            if (last >= 0) *out = entryProvider(window, sidebar->entries[last].source.tag);
        }
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetRuntimeId(SAFEARRAY **out) override {
        *out = nullptr;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_BoundingRectangle(UiaRect *out) override {
        RECT rect{};
        GetWindowRect(window, &rect);
        *out = UiaRect{static_cast<double>(rect.left), static_cast<double>(rect.top), static_cast<double>(rect.right - rect.left),
                       static_cast<double>(rect.bottom - rect.top)};
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetEmbeddedFragmentRoots(SAFEARRAY **out) override {
        *out = nullptr;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE SetFocus() override {
        ::SetFocus(window);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_FragmentRoot(IRawElementProviderFragmentRoot **out) override {
        *out = this;
        AddRef();
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE ElementProviderFromPoint(double x, double y, IRawElementProviderFragment **out) override {
        *out = nullptr;
        Sidebar *sidebar = IsWindow(window) ? of(window) : nullptr;
        if (!sidebar) return S_OK;
        POINT point{static_cast<LONG>(x), static_cast<LONG>(y)};
        ScreenToClient(window, &point);
        const double at = point.y * 96.0 / sidebar->dpi + sidebar->offset;
        for (int index = 0; index < sidebar->count; ++index) {
            const double *frame = sidebar->entries[index].source.frame;
            if (at >= frame[1] && at < frame[1] + frame[3]) { *out = entryProvider(window, sidebar->entries[index].source.tag); break; }
        }
        if (!*out) { *out = this; AddRef(); }
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetFocus(IRawElementProviderFragment **out) override {
        *out = nullptr;
        Sidebar *sidebar = IsWindow(window) ? of(window) : nullptr;
        const int caret = sidebar ? caretOf(sidebar) : -1;
        if (caret >= 0) *out = entryProvider(window, sidebar->entries[caret].source.tag);
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE GetSelection(SAFEARRAY **out) override {
        Sidebar *sidebar = IsWindow(window) ? of(window) : nullptr;
        const int caret = sidebar ? caretOf(sidebar) : -1;
        *out = SafeArrayCreateVector(VT_UNKNOWN, 0, caret >= 0 ? 1 : 0);
        if (!*out) return E_OUTOFMEMORY;
        if (caret >= 0) {
            IRawElementProviderFragment *entry = entryProvider(window, sidebar->entries[caret].source.tag);
            LONG at = 0;
            SafeArrayPutElement(*out, &at, static_cast<IUnknown *>(entry));
            entry->Release();
        }
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_CanSelectMultiple(BOOL *out) override { *out = FALSE; return S_OK; }
    HRESULT STDMETHODCALLTYPE get_IsSelectionRequired(BOOL *out) override { *out = FALSE; return S_OK; }

    static int caretOf(const Sidebar *sidebar) {
        for (int index = 0; index < sidebar->count; ++index) {
            if (sidebar->entries[index].source.flags & NT_SIDEBAR_SELECTED) return index;
        }
        return -1;
    }

private:
    LONG references = 1;
    HWND window;
};

HRESULT STDMETHODCALLTYPE EntryProvider::get_FragmentRoot(IRawElementProviderFragmentRoot **out) {
    *out = nullptr;
    Sidebar *sidebar = nullptr;
    if (find(&sidebar) < 0) return UIA_E_ELEMENTNOTAVAILABLE;
    IRawElementProviderFragment *root = rootOf(sidebar);
    HRESULT result = root->QueryInterface(__uuidof(IRawElementProviderFragmentRoot), reinterpret_cast<void **>(out));
    root->Release();
    return result;
}

IRawElementProviderFragment *entryProvider(HWND window, int64_t tag) {
    return static_cast<IRawElementProviderFragment *>(new EntryProvider(window, tag));
}

// rootOf is the sidebar's one root provider, with a reference for the caller.
IRawElementProviderFragment *rootOf(Sidebar *sidebar) {
    if (!sidebar->automation) sidebar->automation = static_cast<IRawElementProviderFragment *>(new RootProvider(sidebar->window));
    IRawElementProviderFragment *root = sidebar->automation;
    root->AddRef();
    return root;
}

// announceCaret tells a listening screen reader the keyboard's entry changed while the sidebar has the keyboard.
void announceCaret(Sidebar *sidebar, int64_t before) {
    const int caret = RootProvider::caretOf(sidebar);
    if (caret < 0 || GetFocus() != sidebar->window || sidebar->entries[caret].source.tag == before) return;
    IRawElementProviderFragment *entry = entryProvider(sidebar->window, sidebar->entries[caret].source.tag);
    UiaRaiseAutomationEvent(static_cast<EntryProvider *>(entry), UIA_AutomationFocusChangedEventId);
    entry->Release();
}

NtSidebarPoint contentPoint(const Sidebar *sidebar, POINT point, WPARAM keys = 0) {
    return NtSidebarPoint{point.x * 96.0 / sidebar->dpi, point.y * 96.0 / sidebar->dpi + sidebar->offset, 0,
                          (keys & MK_CONTROL ? 1 : 0) | (keys & MK_SHIFT ? 2 : 0)};
}

// askDrop sends the parent NT_SIDEBAR_DRAG for `phase` at `point` (client pixels); 1 when it accepts.
LRESULT askDrop(Sidebar *sidebar, int32_t phase, POINT point) {
    const NtSidebarPoint at = contentPoint(sidebar, point);
    sidebar->drop = NtSidebarDrag{at.x, at.y, phase, -1, 0, -1};
    return SendMessageW(GetParent(sidebar->window), NT_SIDEBAR_DRAG, 0, reinterpret_cast<LPARAM>(&sidebar->drop));
}

void dragTo(Sidebar *sidebar, POINT point) {
    sidebar->dragPoint = point;
    askDrop(sidebar, 1, point);
    InvalidateRect(sidebar->window, nullptr, FALSE);
    RECT client{};
    GetClientRect(sidebar->window, &client);
    const int edge = static_cast<int>(px(sidebar, 24));
    const int scroll = point.y < edge ? -1 : point.y >= client.bottom - edge ? 1 : 0;
    if (scroll != sidebar->scroll) {
        sidebar->scroll = scroll;
        if (scroll) SetTimer(sidebar->window, dragScrollTimer, 30, nullptr); else KillTimer(sidebar->window, dragScrollTimer);
    }
}

// endDrag ends a press or a drag: a drag drops when `drop`, a press that never moved is a click.
void endDrag(Sidebar *sidebar, bool drop, POINT point, WPARAM keys = 0) {
    const bool wasDragging = sidebar->dragging, wasPressed = sidebar->pressed;
    sidebar->pressed = sidebar->dragging = false;
    sidebar->scroll = 0;
    KillTimer(sidebar->window, dragScrollTimer);
    if (GetCapture() == sidebar->window) ReleaseCapture();
    if (wasDragging) {
        askDrop(sidebar, drop ? 2 : 3, point);
        InvalidateRect(sidebar->window, nullptr, FALSE);
    } else if (wasPressed && drop) {
        NtSidebarPoint click = contentPoint(sidebar, point, keys);
        click.kind = 1;
        SendMessageW(GetParent(sidebar->window), NT_SIDEBAR_CLICK, 0, reinterpret_cast<LPARAM>(&click));
    }
}

void updateTip(Sidebar *sidebar, int y) {
    if (!sidebar->tip) return;
    const double at = y * 96.0 / sidebar->dpi + sidebar->offset;
    int found = -1;
    for (int index = 0; index < sidebar->count; ++index) {
        const double *frame = sidebar->entries[index].source.frame;
        if (at >= frame[1] && at < frame[1] + frame[3]) { found = index; break; }
    }
    if (found == sidebar->tipEntry) return;
    sidebar->tipEntry = found;
    // an entry drawn cut short tips its whole name and info line, and one with a tip of its own adds it
    static wchar_t text[1024];
    text[0] = 0;
    if (found >= 0 && (sidebar->entries[found].source.flags & NT_SIDEBAR_TIPPED)) {
        const Entry &entry = sidebar->entries[found];
        wcsncpy_s(text, 1024, entry.title ? entry.title : L"", _TRUNCATE);
        if (entry.info && entry.info[0]) {
            wcsncat_s(text, 1024, L"\n", _TRUNCATE);
            wcsncat_s(text, 1024, entry.info, _TRUNCATE);
        }
    }
    if (found >= 0 && sidebar->entries[found].tip && sidebar->entries[found].tip[0]) {
        if (text[0]) wcsncat_s(text, 1024, L"\n", _TRUNCATE);
        wcsncat_s(text, 1024, sidebar->entries[found].tip, _TRUNCATE);
    }
    // a refresh that leaves the same text under the pointer keeps the tip being read
    if (wcscmp(text, sidebar->tipText) == 0) return;
    wcsncpy_s(sidebar->tipText, 1024, text, _TRUNCATE);
    SendMessageW(sidebar->tip, TTM_POP, 0, 0);
    TTTOOLINFOW info{};
    info.cbSize = TTTOOLINFOW_V2_SIZE;
    info.hwnd = sidebar->window;
    info.uId = 1;
    info.lpszText = text;
    SendMessageW(sidebar->tip, TTM_UPDATETIPTEXTW, 0, reinterpret_cast<LPARAM>(&info));
}

// retip answers the entry now under a pointer that stayed put while the entries or the scroll moved under it
void retip(Sidebar *sidebar) {
    if (!sidebar->tip) return;
    sidebar->tipEntry = -2;
    POINT point{};
    RECT client{};
    GetCursorPos(&point);
    ScreenToClient(sidebar->window, &point);
    GetClientRect(sidebar->window, &client);
    updateTip(sidebar, PtInRect(&client, point) ? point.y : -1000000);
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
        if (sidebar->tip) {
            TTTOOLINFOW info{};
            info.cbSize = TTTOOLINFOW_V2_SIZE;
            info.hwnd = window;
            info.uId = 1;
            GetClientRect(window, &info.rect);
            SendMessageW(sidebar->tip, TTM_NEWTOOLRECTW, 0, reinterpret_cast<LPARAM>(&info));
        }
        return 0;
    case WM_MOUSEMOVE: {
        const POINT point{GET_X_LPARAM(lParam), GET_Y_LPARAM(lParam)};
        if (sidebar->dragging) {
            dragTo(sidebar, point);
            return 0;
        }
        if (sidebar->pressed && (abs(point.x - sidebar->press.x) > GetSystemMetrics(SM_CXDRAG) ||
                                 abs(point.y - sidebar->press.y) > GetSystemMetrics(SM_CYDRAG))) {
            // the parent says whether what was pressed can be dragged
            if (askDrop(sidebar, 0, sidebar->press)) {
                sidebar->dragging = true;
                SendMessageW(sidebar->tip, TTM_POP, 0, 0);
                dragTo(sidebar, point);
            } else {
                endDrag(sidebar, false, point);
            }
            return 0;
        }
        if (!sidebar->pressed) {
            const double at = point.y * 96.0 / sidebar->dpi + sidebar->offset;
            int found = -1;
            for (int index = 0; index < sidebar->count && found < 0; ++index) {
                const double *frame = sidebar->entries[index].source.frame;
                if (at >= frame[1] && at < frame[1] + frame[3]) found = index;
            }
            setHover(sidebar, found);
            if (!sidebar->leaveTracked) {
                TRACKMOUSEEVENT track{sizeof(track), TME_LEAVE, window, 0};
                sidebar->leaveTracked = TrackMouseEvent(&track);
            }
            updateTip(sidebar, point.y);
        }
        return 0;
    }
    case WM_MOUSELEAVE:
        sidebar->leaveTracked = false;
        setHover(sidebar, -1);
        return 0;
    case WM_LBUTTONUP:
        endDrag(sidebar, true, POINT{GET_X_LPARAM(lParam), GET_Y_LPARAM(lParam)}, wParam);
        return 0;
    case WM_CAPTURECHANGED:
        if (reinterpret_cast<HWND>(lParam) != window && (sidebar->pressed || sidebar->dragging)) endDrag(sidebar, false, sidebar->press);
        return 0;
    case WM_RBUTTONDOWN:
        if (sidebar->dragging || sidebar->pressed) {
            endDrag(sidebar, false, sidebar->press);
            return 0;
        }
        break;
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
        if (wParam == dragScrollTimer && sidebar->dragging) {
            // where the drag last saw the pointer: it does not move while the view scrolls under it
            const POINT point = sidebar->dragPoint;
            stopGlide(sidebar);
            scrollTo(sidebar, clamped(sidebar, sidebar->offset + sidebar->scroll * (sidebar->fontSize + 15) / 4));
            dragTo(sidebar, point);
            return 0;
        }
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
        if (wParam == VK_ESCAPE && (sidebar->dragging || sidebar->pressed)) {
            endDrag(sidebar, false, sidebar->press);
            return 0;
        }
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
        // a click acts on release, so a press can become a drag
        SetFocus(window);
        SetCapture(window);
        sidebar->pressed = true;
        sidebar->press = POINT{GET_X_LPARAM(lParam), GET_Y_LPARAM(lParam)};
        return 0;
    case WM_LBUTTONDBLCLK: {
        SetFocus(window);
        // the point in 96-DPI content units; Swift's layout finds the entry and part
        NtSidebarPoint point{GET_X_LPARAM(lParam) * 96.0 / sidebar->dpi, GET_Y_LPARAM(lParam) * 96.0 / sidebar->dpi + sidebar->offset,
                             2,
                             (GetKeyState(VK_CONTROL) < 0 ? 1 : 0) | (GetKeyState(VK_SHIFT) < 0 ? 2 : 0)};
        SendMessageW(GetParent(window), NT_SIDEBAR_CLICK, 0, reinterpret_cast<LPARAM>(&point));
        return 0;
    }
    case WM_NCHITTEST:
        if (SendMessageW(GetParent(window), NT_DIVIDER_HIT, 0, lParam)) return HTTRANSPARENT;
        break;
    case WM_GETOBJECT:
        if (static_cast<long>(lParam) == UiaRootObjectId) {
            IRawElementProviderFragment *root = rootOf(sidebar);
            IRawElementProviderSimple *simple = nullptr;
            root->QueryInterface(__uuidof(IRawElementProviderSimple), reinterpret_cast<void **>(&simple));
            const LRESULT result = UiaReturnRawElementProvider(window, wParam, lParam, simple);
            simple->Release();
            root->Release();
            return result;
        }
        break;
    case WM_NCDESTROY:
        if (sidebar->automation) {
            UiaReturnRawElementProvider(window, 0, 0, nullptr);
            sidebar->automation->Release();
        }
        endEdit(sidebar, false);
        if (sidebar->tip) DestroyWindow(sidebar->tip);
        release(sidebar);
        delete sidebar;
        SetWindowLongPtrW(window, GWLP_USERDATA, 0);
        return 0;
    default:
        break;
    }
    return DefWindowProcW(window, message, wParam, lParam);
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
    sidebar->tip = static_cast<HWND>(nt_tooltip_create(window));
    if (sidebar->tip) {
        TTTOOLINFOW info{};
        info.cbSize = TTTOOLINFOW_V2_SIZE;
        info.uFlags = TTF_SUBCLASS;
        info.hwnd = window;
        info.uId = 1;
        info.lpszText = const_cast<wchar_t *>(L"");
        SendMessageW(sidebar->tip, TTM_ADDTOOLW, 0, reinterpret_cast<LPARAM>(&info));
        SendMessageW(sidebar->tip, TTM_SETMAXTIPWIDTH, 0, MulDiv(480, static_cast<int>(dpi), 96));
    }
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
    const int caret = RootProvider::caretOf(sidebar);
    const int64_t caretTag = caret >= 0 ? sidebar->entries[caret].source.tag : 0;
    release(sidebar);
    sidebar->entries = count > 0 ? new Entry[count] : nullptr;
    for (int index = 0; index < count; ++index) {
        Entry &entry = sidebar->entries[index];
        entry.source = entries[index];
        entry.title = copy(entries[index].title);
        entry.info = copy(entries[index].info_text);
        entry.tip = copy(entries[index].tip_text);
        entry.glyph[0] = 0;
        if (entries[index].glyph_text) wcsncpy_s(entry.glyph, reinterpret_cast<const wchar_t *>(entries[index].glyph_text), _TRUNCATE);
        const int runs = entries[index].run_count > 0 ? entries[index].run_count : 0;
        entry.runs = runs ? new uint32_t[runs * 4] : nullptr;
        if (runs) memcpy(entry.runs, entries[index].runs, runs * 4 * sizeof(uint32_t));
        entry.source.title = entry.source.info_text = entry.source.glyph_text = entry.source.tip_text = nullptr;
        entry.source.runs = nullptr;
    }
    sidebar->count = count;
    sidebar->tipEntry = -2;
    if (sidebar->hover >= count) sidebar->hover = -1;
    sidebar->contentHeight = content_height;
    sidebar->fontSize = font_size;
    sidebar->infoSize = info_size;
    // a re-layout keeps a glide heading where it was going, not where the view stood
    if (sidebar->gliding) sidebar->target = clamped(sidebar, sidebar->target);
    else sidebar->offset = offset;
    updateScrollBar(sidebar);
    InvalidateRect(sidebar->window, nullptr, FALSE);
    retip(sidebar);
    announceCaret(sidebar, caretTag);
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
    for (int index = 0; index < sidebar->count; ++index) {
        const Entry &entry = sidebar->entries[index];
        if (!(entry.source.flags & NT_SIDEBAR_BLINK) || !has(entry.source.glyph) || !entry.glyph[0]) continue;
        const RECT rect = glyphBounds(sidebar, entry.source);
        InvalidateRect(sidebar->window, &rect, FALSE);
    }
}

extern "C" void nt_sidebar_observe_paint(nt_sidebar_painted_fn observer) { paintObserver = observer; }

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

extern "C" int32_t nt_sidebar_progress_frame(void *view, int32_t phase) {
    Sidebar *sidebar = of(static_cast<HWND>(view));
    if (!sidebar) return 0;
    sidebar->progressPhase = phase;
    bool any = false;
    for (int index = 0; index < sidebar->count; ++index) {
        const NtSidebarEntry &entry = sidebar->entries[index].source;
        if (entry.progress_state != 3 || !has(entry.progress)) continue;
        any = true;
        RECT rect = pixels(sidebar, entry.progress);
        rect.right = rect.right + 1;
        InvalidateRect(sidebar->window, &rect, FALSE);
    }
    return any;
}

extern "C" void nt_sidebar_apply_colors(void *view) {
    Sidebar *sidebar = of(static_cast<HWND>(view));
    if (!sidebar) return;
    // the scroll bar follows the theme's lightness
    SetWindowTheme(sidebar->window, nt_chrome_is_dark() ? L"DarkMode_Explorer" : L"Explorer", nullptr);
    if (sidebar->editBrush) {
        DeleteObject(sidebar->editBrush);
        sidebar->editBrush = CreateSolidBrush(nt_chrome_sb_highlight());
    }
    RedrawWindow(sidebar->window, nullptr, nullptr, RDW_INVALIDATE | RDW_FRAME | RDW_ALLCHILDREN);
}

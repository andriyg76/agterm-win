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

// InfoRun is a styled stretch of an info line: `length` UTF-16 units, SidebarInfoLine's flags, its tint for either chrome.
struct InfoRun {
    int length;
    int flags;
    COLORREF light, dark;
};
constexpr int runBold = 1, runItalic = 2, runCode = 4, runDim = 8, runColored = 16, runSymbol = 32;
constexpr int maxRuns = 16;

// Decoration is how a row is drawn past its title: its icon in the image column; what an agent reported for a session,
// a status glyph drawn at the row's right edge and an info line drawn under its title, which makes the row one and a half
// rows tall; and the row's tint, on its icon or name.
// A fixed table, since NativeShim links no C++ library; a sidebar past its size draws its later rows plain.
struct Decoration {
    HTREEITEM item;
    int64_t tag;
    wchar_t icon;
    int iconStyle;
    wchar_t glyph[8];
    COLORREF color;
    bool blink;
    wchar_t info[256];
    InfoRun runs[maxRuns];
    int runCount;
    COLORREF tintLight, tintDark;
    int tintParts;
    RECT glyphAt;  // where the glyph was last drawn, which a pulse frame repaints alone
    bool infoClipped;  // whether the info line was last drawn cut short, which the infotip then shows whole
};

constexpr int tintIcon = 1, tintName = 2;
constexpr int iconFilled = 1, iconDim = 2;

COLORREF tintColor(const Decoration &decoration) { return nt_chrome_is_dark() ? decoration.tintDark : decoration.tintLight; }

// The icon column: a Segoe MDL2 Assets glyph `iconPixels` high at 96 DPI and a gap before the title. The tree reserves
// it through a blank image list, so its own label, hit test and rename box sit after the icon.
constexpr int iconPixels = 14, iconGap = 6;
constexpr wchar_t treeIconsProp[] = L"agterm.tree.icons";
// a workspace row draws no fold button; the column stays, since a top-level session's triangle still needs it
constexpr wchar_t treeNoChevronsProp[] = L"agterm.tree.nochevrons";

// nt_tree_set_metrics's text size and row height, in 1/16 pixel at 96 DPI
constexpr wchar_t treeFontProp[] = L"agterm.tree.font", treeRowProp[] = L"agterm.tree.row";

double treeMetric(HWND tree, const wchar_t *prop, double fallback) {
    auto stored = reinterpret_cast<uintptr_t>(GetPropW(tree, prop));
    return stored ? stored / 16.0 : fallback;
}

// A row is two of the tree's item heights, one with an info line three, so it is a Mac's row plus half of one
constexpr int rowUnits = 2, infoRowUnits = 3;

constexpr int maxDecorations = 512;
Decoration decorations[maxDecorations];
int decorationCount = 0;
int blinkLevel = 0;  // 0 opaque to 255 faded into the row's background, the pulse's current frame

// A row's decoration by its tag (session n > 0, workspace -n), one past its index: custom draw asks for every row on
// every paint. A row past the maps' size draws plain.
constexpr int maxTags = 1024;
short sessionSlots[maxTags + 1], groupSlots[maxTags + 1];

short *slotOf(int64_t tag) {
    if (tag > 0 && tag <= maxTags) return &sessionSlots[tag];
    if (tag < 0 && -tag <= maxTags) return &groupSlots[-tag];
    return nullptr;
}

// A session row's OSC 9;4 bar by its tag, kept apart from its decoration so a report never redraws the rest of the row.
// `state` is 0 for none, else nt_tree_progress's; `at` is where the bar was last drawn, which an animation frame repaints.
struct RowProgress {
    int32_t state;
    int32_t percent;
    wchar_t label[64];
    RECT at;
};
RowProgress rowProgress[maxTags + 1];
int progressPhase = -1;  // the indeterminate segment's place along its slide in thousandths, -1 held still in the middle

RowProgress *progressOf(int64_t tag) { return tag > 0 && tag <= maxTags && rowProgress[tag].state ? &rowProgress[tag] : nullptr; }

Decoration *findDecoration(int64_t tag) {
    const short *slot = slotOf(tag);
    return slot && *slot ? &decorations[*slot - 1] : nullptr;
}

void clearDecorations() {
    decorationCount = 0;
    memset(sessionSlots, 0, sizeof(sessionSlots));
    memset(groupSlots, 0, sizeof(groupSlots));
    memset(rowProgress, 0, sizeof(rowProgress));
}

COLORREF blend(COLORREF from, COLORREF to, int level) {
    auto mix = [level](int a, int b) { return a + (b - a) * level / 255; };
    return RGB(mix(GetRValue(from), GetRValue(to)), mix(GetGValue(from), GetGValue(to)), mix(GetBValue(from), GetBValue(to)));
}

// symbolFont is the sidebar's dot font. A glyph, not Ellipse: GDI fills shapes without antialiasing, ClearType smooths
// text; and Segoe UI's own U+25CF is much smaller than its glyph box, so a lone circle draws as this font's U+2B24.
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

constexpr wchar_t largeCircle[] = L"\u2B24";

// drawIcon paints a row's icon in the image column before its label, on the title's line: in the row's text color, its
// tint's when the tint takes the icon, the dim color for a disconnected remote session; a filled icon (a Mac's filled or
// heavier symbol) on a rounded backing of its color.
void drawIcon(HWND window, HDC dc, HTREEITEM handle, int middle, const RECT &label, const Decoration &decoration, COLORREF text) {
    const int size = draw::scaled(window, iconPixels), gap = draw::scaled(window, iconGap);
    const RECT at{label.left - gap - size, middle - size / 2, label.left - gap, middle - size / 2 + size};
    const COLORREF color = decoration.iconStyle & iconDim ? nt_chrome_sb_dim() : decoration.tintParts & tintIcon ? tintColor(decoration) : text;
    if (decoration.iconStyle & iconFilled) {
        const COLORREF behind = TreeView_GetItemState(window, handle, TVIS_SELECTED) & TVIS_SELECTED ? nt_chrome_sb_highlight() : nt_chrome_sb_bg();
        const int pad = draw::scaled(window, 3);
        const RECT backing{at.left - pad, at.top - pad, at.right + pad, at.bottom + pad};
        draw::Painter painter(dc, backing);
        painter.fill(backing, behind);
        painter.round(backing, static_cast<float>(draw::scaled(window, 4)), draw::mix(behind, color, 0.3), 0, 0);
    }
    const auto oldFont = SelectObject(dc, draw::glyphs(window, iconPixels));
    SetTextColor(dc, color);
    RECT box = at;
    DrawTextW(dc, &decoration.icon, 1, &box, DT_SINGLELINE | DT_CENTER | DT_VCENTER | DT_NOPREFIX | DT_NOCLIP);
    SelectObject(dc, oldFont);
}

// coverButton paints over a row's fold button in the row's background
void coverButton(HWND window, HDC dc, HTREEITEM handle) {
    RECT row{}, label{};
    if (!TreeView_GetItemRect(window, handle, &row, FALSE) || !TreeView_GetItemRect(window, handle, &label, TRUE)) return;
    int imageWidth = 0, imageHeight = 0;
    if (HIMAGELIST icons = TreeView_GetImageList(window, TVSIL_NORMAL)) ImageList_GetIconSize(icons, &imageWidth, &imageHeight);
    // the tree draws no lines, so left of the icon column a row holds nothing but its button
    const RECT cell{row.left, row.top, label.left - imageWidth, row.bottom};
    const bool selected = (TreeView_GetItemState(window, handle, TVIS_SELECTED) & TVIS_SELECTED) != 0;
    HBRUSH brush = CreateSolidBrush(selected ? nt_chrome_sb_highlight() : nt_chrome_sb_bg());
    FillRect(dc, &cell, brush);
    DeleteObject(brush);
}

// textFormat is Segoe UI `size` pixels high on one line, trimmed with an ellipsis; the few sizes the sidebar draws are kept
IDWriteTextFormat *textFormat(float size) {
    static struct {
        float size;
        IDWriteTextFormat *format;
    } cache[4];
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
    auto &slot = cache[next++ % 4];
    if (slot.format) slot.format->Release();
    slot = {size, format};
    return format;
}

// Line is one line of sidebar text laid out `width` wide: its layout, null without DirectWrite, and its height
struct Line {
    IDWriteTextLayout *layout = nullptr;
    float height = 0;
    bool clipped = false;
    Line(const wchar_t *text, float size, float width) {
        IDWriteTextFormat *format = textFormat(size);
        if (!format || FAILED(draw::writer()->CreateTextLayout(text, static_cast<UINT32>(wcslen(text)), format, width > 0 ? width : 0, 1e4f,
                                                              &layout))) {
            layout = nullptr;
            return;
        }
        DWRITE_TEXT_METRICS metrics{};
        layout->GetMetrics(&metrics);
        height = metrics.height;
        // the metrics are of the trimmed line, never wider than the layout: only the line says it lost text
        DWRITE_LINE_METRICS line{};
        UINT32 lines = 0;
        const HRESULT read = layout->GetLineMetrics(&line, 1, &lines);
        clipped = lines > 1 || (SUCCEEDED(read) && line.isTrimmed);
    }
    Line(const Line &) = delete;
    Line &operator=(const Line &) = delete;
    ~Line() {
        if (layout) layout->Release();
    }
};

// infoColor is a run's color as a Mac's SidebarInfoCellView takes it, over `behind`: its tint, faded when dim; else the
// row's text faded, less on a selected row
COLORREF infoColor(int flags, COLORREF tint, bool selected, COLORREF foreground, COLORREF behind) {
    const bool dim = flags & runDim;
    if (flags & runColored) return dim ? draw::mix(behind, tint, 0.55) : tint;
    return draw::mix(behind, foreground, selected ? (dim ? 0.6 : 0.85) : (dim ? 0.38 : 0.62));
}

// styleInfo gives each run of `line` its weight, slant, family and color
void styleInfo(const Line &line, draw::Painter &painter, const Decoration &decoration, bool selected, COLORREF foreground,
               COLORREF behind) {
    const bool dark = nt_chrome_is_dark();
    UINT32 at = 0;
    for (int index = 0; index < decoration.runCount; ++index) {
        const InfoRun &run = decoration.runs[index];
        const DWRITE_TEXT_RANGE range{at, static_cast<UINT32>(run.length)};
        at += range.length;
        if (run.flags & runBold) line.layout->SetFontWeight(DWRITE_FONT_WEIGHT_SEMI_BOLD, range);
        if (run.flags & runItalic) line.layout->SetFontStyle(DWRITE_FONT_STYLE_ITALIC, range);
        if (run.flags & runCode) line.layout->SetFontFamilyName(L"Cascadia Mono", range);
        if (run.flags & runSymbol) line.layout->SetFontFamilyName(L"Segoe UI Symbol", range);
        const COLORREF color = infoColor(run.flags, dark ? run.dark : run.light, selected, foreground, behind);
        if (IUnknown *brush = painter.brush(color)) line.layout->SetDrawingEffect(brush, range);
    }
}

// drawDecoration paints a row's glyph and icon, and its title over the default label the tree drew in the background
// color, with the info line under it. Name and info form one block as a Mac's SidebarInfoMetrics lays them out, the
// info line lifted into the name's band by the density's spacing, centered in the row.
// drawChevron draws a Mac's disclosure chevron, right when folded and down when open, in the button column before the
// icon column, on the name's line rather than the row's middle where the unthemed tree draws its plus box
void drawChevron(HWND window, HDC dc, HTREEITEM handle, const RECT &label, int middle) {
    int imageWidth = 0, imageHeight = 0;
    if (HIMAGELIST icons = TreeView_GetImageList(window, TVSIL_NORMAL)) ImageList_GetIconSize(icons, &imageWidth, &imageHeight);
    const int right = label.left - imageWidth, column = TreeView_GetIndent(window);
    const RECT at{right - column, middle - column, right, middle + column};
    const bool open = (TreeView_GetItemState(window, handle, TVIS_EXPANDED) & TVIS_EXPANDED) != 0;
    const wchar_t chevron = open ? 0xE70D : 0xE76C;  // ChevronDown, ChevronRight
    const auto oldFont = SelectObject(dc, draw::glyphs(window, 10));
    SetTextColor(dc, nt_chrome_sb_dim());
    RECT box = at;
    DrawTextW(dc, &chevron, 1, &box, DT_SINGLELINE | DT_CENTER | DT_VCENTER | DT_NOPREFIX | DT_NOCLIP);
    SelectObject(dc, oldFont);
}

void drawDecoration(const NMTVCUSTOMDRAW *draw, HTREEITEM handle, Decoration &decoration, COLORREF text, bool chevron) {
    HWND window = draw->nmcd.hdr.hwndFrom;
    HDC dc = draw->nmcd.hdc;
    RECT row{}, label{};
    TreeView_GetItemRect(window, handle, &row, FALSE);
    TreeView_GetItemRect(window, handle, &label, TRUE);
    const auto dpi = GetDpiForWindow(window);
    const bool selected = (TreeView_GetItemState(window, handle, TVIS_SELECTED) & TVIS_SELECTED) != 0;
    const COLORREF behind = selected ? nt_chrome_sb_highlight() : nt_chrome_sb_bg();
    const int margin = MulDiv(8, dpi, 96);
    const int band = TreeView_GetItemHeight(window) * rowUnits;
    const double base = treeMetric(window, treeFontProp, 13);
    const float infoSize = static_cast<float>((base - 1.5 < 9 ? 9 : base - 1.5) * dpi / 96);
    const bool compact = GetPropW(window, L"agtermCompact") != nullptr;
    const int spacing = MulDiv(compact ? 4 : 6, dpi, 96);

    int glyphWidth = 0;
    SIZE glyphSize{};
    const bool circle = decoration.glyph[0] == L'●' && !decoration.glyph[1];
    const wchar_t *glyph = circle ? largeCircle : decoration.glyph;
    if (decoration.glyph[0]) {
        const auto oldFont = circle ? SelectObject(dc, symbolFont(dpi)) : nullptr;
        GetTextExtentPoint32W(dc, glyph, static_cast<int>(wcslen(glyph)), &glyphSize);
        glyphWidth = glyphSize.cx;
        if (oldFont) SelectObject(dc, oldFont);
    }
    const float left = static_cast<float>(label.left + 2);
    const float width = static_cast<float>(row.right - margin - (glyphWidth ? glyphWidth + margin / 2 : 0)) - left;

    wchar_t title[512] = {};
    TVITEMW item{};
    item.mask = TVIF_TEXT;
    item.hItem = handle;
    item.pszText = title;
    item.cchTextMax = 512;
    SendMessageW(window, TVM_GETITEMW, 0, reinterpret_cast<LPARAM>(&item));
    const Line name(title, static_cast<float>(base * dpi / 96), width);
    const Line info(decoration.info, infoSize, width);
    // the name's band: the whole row, or the top of the block a Mac's info row is, its extra height split above and below
    int bandTop = row.top;
    int bandBottom = row.bottom;
    if (decoration.info[0]) {
        const int block = band + static_cast<int>(info.height + 0.5f);
        bandTop = row.top + (row.bottom - row.top - block) / 2;
        bandBottom = bandTop + band;
    }
    const int middle = (bandTop + bandBottom) / 2;
    decoration.infoClipped = info.clipped;

    const auto oldMode = SetBkMode(dc, TRANSPARENT);
    const auto oldColor = GetTextColor(dc);
    if (decoration.glyph[0]) {
        // a Mac fades the glyph's opacity, so it fades into whatever is behind it: the selection's highlight or the sidebar
        const auto color = decoration.blink ? blend(decoration.color, behind, blinkLevel) : decoration.color;
        const auto oldFont = circle ? SelectObject(dc, symbolFont(dpi)) : nullptr;
        RECT at{row.right - margin - glyphWidth, middle - glyphSize.cy / 2 - 1, row.right - margin, middle + glyphSize.cy / 2 + 1};
        SetTextColor(dc, color);
        DrawTextW(dc, glyph, -1, &at, DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_NOCLIP);
        if (oldFont) SelectObject(dc, oldFont);
        decoration.glyphAt = at;
    }
    if (chevron) drawChevron(window, dc, handle, label, middle);
    if (decoration.icon && GetPropW(window, treeIconsProp)) drawIcon(window, dc, handle, middle, label, decoration, text);
    const COLORREF titleColor = decoration.tintParts & tintName ? tintColor(decoration) : text;
    bool drawn = false;
    if (name.layout && (info.layout || !decoration.info[0])) {
        draw::Painter painter(dc, row);
        const float titleTop = middle - name.height / 2;
        drawn = painter.text(name.layout, left, titleTop, titleColor);
        if (drawn && decoration.info[0]) {
            const COLORREF foreground = selected ? nt_chrome_sel_text() : nt_chrome_sb_text();
            styleInfo(info, painter, decoration, selected, foreground, behind);
            painter.text(info.layout, left, static_cast<float>(bandBottom - spacing), infoColor(0, 0, selected, foreground, behind));
        }
    }
    if (!drawn) {
        // GDI when DirectWrite is missing: monochrome, unstyled
        RECT top{label.left + 2, bandTop, static_cast<LONG>(left + width), bandBottom};
        RECT bottom{label.left + 2, bandBottom - spacing, static_cast<LONG>(left + width), row.bottom};
        SetTextColor(dc, titleColor);
        DrawTextW(dc, title, -1, &top, DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS);
        if (decoration.info[0]) {
            SetTextColor(dc, nt_chrome_sb_dim());
            DrawTextW(dc, decoration.info, -1, &bottom, DT_SINGLELINE | DT_TOP | DT_NOPREFIX | DT_END_ELLIPSIS);
        }
    }
    SetTextColor(dc, oldColor);
    SetBkMode(dc, oldMode);
}

void paintRect(HDC dc, const RECT &rect, COLORREF color) {
    if (IsRectEmpty(&rect)) return;
    HBRUSH brush = CreateSolidBrush(color);
    FillRect(dc, &rect, brush);
    DeleteObject(brush);
}

// drawProgress paints a session row's 2 px bar along its bottom edge under the text, as a Mac's SidebarProgressBar: the
// accent for a running report, red for an error, amber for a pause, the whole track when either has no percent, and a
// 30% segment sliding along it while indeterminate.
void drawProgress(const NMTVCUSTOMDRAW *draw, HTREEITEM handle, RowProgress &progress) {
    HWND window = draw->nmcd.hdr.hwndFrom;
    RECT row{}, label{};
    TreeView_GetItemRect(window, handle, &row, FALSE);
    TreeView_GetItemRect(window, handle, &label, TRUE);
    const auto dpi = GetDpiForWindow(window);
    const int height = MulDiv(2, dpi, 96), gap = MulDiv(1, dpi, 96);
    RECT track{label.left + 2, row.bottom - gap - height, row.right - MulDiv(8, dpi, 96), row.bottom - gap};
    if (track.right <= track.left) return;
    progress.at = track;
    paintRect(draw->nmcd.hdc, track, RGB(0x3B, 0x3D, 0x47));
    const bool dark = nt_chrome_is_dark();
    const COLORREF color = progress.state == 2 ? (dark ? RGB(0xFF, 0x45, 0x3A) : RGB(0xFF, 0x3B, 0x30))
                         : progress.state == 4 ? (dark ? RGB(0xFF, 0x9F, 0x0A) : RGB(0xFF, 0x95, 0x00))
                         : nt_chrome_accent();
    const int width = track.right - track.left;
    RECT bar = track;
    if (progress.state == 3) {
        const int segment = width * 3 / 10;
        bar.left = progressPhase < 0 ? track.left + (width - segment) / 2 : track.left - segment + (width + segment) * progressPhase / 1000;
        bar.right = bar.left + segment;
        IntersectRect(&bar, &bar, &track);
    } else {
        bar.right = track.left + width * (progress.percent < 0 ? 100 : progress.percent) / 100;
    }
    paintRect(draw->nmcd.hdc, bar, color);
}

int64_t itemTag(HWND tree, HTREEITEM node) {
    if (!node) return 0;
    TVITEMW item{};
    item.hItem = node;
    item.mask = TVIF_PARAM;
    return SendMessageW(tree, TVM_GETITEMW, 0, reinterpret_cast<LPARAM>(&item)) ? item.lParam : 0;
}

// A sidebar drag in progress: the dragged row's tag and the row and zone the parent last accepted (zone 0 refuses).
struct Drag {
    HWND tree;
    int64_t source;
    HTREEITEM over;
    int32_t zone, shown;
    int scroll;
    HWND focus;  // where the keyboard was, back after the drag; the tree holds it meanwhile so Esc reaches it
};
Drag drag{};
constexpr UINT_PTR dragScrollTimer = 0x4E54;

// lastShown is a row's last visible descendant, where a gap after an open row's whole group is marked
HTREEITEM lastShown(HWND tree, HTREEITEM item) {
    while (TreeView_GetItemState(tree, item, TVIS_EXPANDED) & TVIS_EXPANDED) {
        HTREEITEM child = TreeView_GetChild(tree, item);
        if (!child) break;
        for (HTREEITEM next = child; next; next = TreeView_GetNextSibling(tree, next)) child = next;
        item = child;
    }
    return item;
}

void showDrop(HWND tree) {
    TreeView_SelectDropTarget(tree, drag.shown == 2 ? drag.over : nullptr);
    if (drag.shown == 1 || drag.shown >= 3) {
        TreeView_SetInsertMark(tree, drag.shown == 4 ? lastShown(tree, drag.over) : drag.over, drag.shown >= 3);
    } else {
        TreeView_SetInsertMark(tree, nullptr, FALSE);
    }
    SetCursor(LoadCursorW(nullptr, drag.shown ? MAKEINTRESOURCEW(32512) : MAKEINTRESOURCEW(32648)));  // IDC_ARROW, IDC_NO
}

void dragTo(HWND tree, POINT point) {
    TVHITTESTINFO hit{};
    hit.pt = point;
    HTREEITEM item = TreeView_HitTest(tree, &hit);
    int32_t zone = 0;
    if (item) {
        RECT row{};
        TreeView_GetItemRect(tree, item, &row, FALSE);
        const int third = (row.bottom - row.top) / 3;
        zone = point.y < row.top + third ? 0 : point.y >= row.bottom - third ? 2 : 1;
    }
    if (item != drag.over || zone != drag.zone) {
        drag.over = item;
        drag.zone = zone;
        NtTreeDrag query{drag.source, itemTag(tree, item), zone, 0};
        drag.shown = item ? static_cast<int32_t>(SendMessageW(GetParent(tree), NT_TREE_DRAG, 0, reinterpret_cast<LPARAM>(&query))) : 0;
    }
    showDrop(tree);
    RECT client{};
    GetClientRect(tree, &client);
    const int edge = MulDiv(16, static_cast<int>(GetDpiForWindow(tree)), 96);
    const int scroll = point.y < client.top + edge ? -1 : point.y >= client.bottom - edge ? 1 : 0;
    if (scroll != drag.scroll) {
        drag.scroll = scroll;
        if (scroll) SetTimer(tree, dragScrollTimer, 60, nullptr); else KillTimer(tree, dragScrollTimer);
    }
}

void endDrag(HWND tree, bool drop) {
    if (!drag.tree) return;
    const Drag ended = drag;
    drag = Drag{};
    KillTimer(tree, dragScrollTimer);
    TreeView_SelectDropTarget(tree, nullptr);
    TreeView_SetInsertMark(tree, nullptr, FALSE);
    if (GetCapture() == tree) ReleaseCapture();
    if (ended.focus && IsWindow(ended.focus)) SetFocus(ended.focus);
    if (!drop || !ended.shown || !ended.over) return;
    NtTreeDrag query{ended.source, itemTag(tree, ended.over), ended.zone, 1};
    SendMessageW(GetParent(tree), NT_TREE_DRAG, 0, reinterpret_cast<LPARAM>(&query));
}

// snapScroll goes on scrolling the way a scroll went, `down` or up, until the top row shows whole: the tree scrolls by
// its item height, a part of a row
void snapScroll(HWND tree, bool down) {
    for (int step = 0; step < infoRowUnits; ++step) {
        HTREEITEM first = TreeView_GetFirstVisible(tree);
        RECT rect{};
        if (!first || !TreeView_GetItemRect(tree, first, &rect, FALSE) || rect.top >= 0) return;
        DefSubclassProc(tree, WM_VSCROLL, down ? SB_LINEDOWN : SB_LINEUP, 0);
    }
}

LRESULT CALLBACK treeProcedure(HWND tree, UINT message, WPARAM wParam, LPARAM lParam, UINT_PTR, DWORD_PTR) {
    if (drag.tree == tree) {
        switch (message) {
        case WM_MOUSEMOVE: dragTo(tree, POINT{GET_X_LPARAM(lParam), GET_Y_LPARAM(lParam)}); return 0;
        case WM_LBUTTONUP: endDrag(tree, true); return 0;
        case WM_RBUTTONDOWN: endDrag(tree, false); return 0;
        case WM_KEYDOWN:
            if (wParam == VK_ESCAPE) endDrag(tree, false);
            return 0;
        case WM_CAPTURECHANGED:
            if (reinterpret_cast<HWND>(lParam) != tree) endDrag(tree, false);
            return 0;
        case WM_SETCURSOR: return TRUE;
        case WM_TIMER:
            if (wParam == dragScrollTimer) {
                SendMessageW(tree, WM_VSCROLL, drag.scroll < 0 ? SB_LINEUP : SB_LINEDOWN, 0);
                POINT point{};
                GetCursorPos(&point);
                ScreenToClient(tree, &point);
                drag.over = nullptr;
                dragTo(tree, point);
                return 0;
            }
            break;
        default: break;
        }
    }
    if (message == WM_NCHITTEST && SendMessageW(GetParent(tree), NT_DIVIDER_HIT, 0, lParam)) return HTTRANSPARENT;
    if (message == WM_LBUTTONDOWN && (wParam & (MK_CONTROL | MK_SHIFT))) {
        TVHITTESTINFO hit{};
        hit.pt = {GET_X_LPARAM(lParam), GET_Y_LPARAM(lParam)};
        // a modified click marks a session row for a drag of several and leaves the selection; a group row takes it as usual
        if (TreeView_HitTest(tree, &hit) && !(hit.flags & TVHT_ONITEMBUTTON) && itemTag(tree, hit.hItem) > 0) {
            SetFocus(tree);
            SendMessageW(GetParent(tree), NT_TREE_MARK, (wParam & MK_CONTROL) ? 1 : 2, static_cast<LPARAM>(itemTag(tree, hit.hItem)));
            return 0;
        }
    }
    if (message == WM_KEYDOWN && wParam == VK_ESCAPE) SendMessageW(GetParent(tree), NT_TREE_MARK, 0, 0);
    if ((message == WM_LBUTTONDOWN || message == WM_LBUTTONDBLCLK) && GetPropW(tree, treeNoChevronsProp)) {
        TVHITTESTINFO hit{};
        hit.pt = {GET_X_LPARAM(lParam), GET_Y_LPARAM(lParam)};
        // a hidden chevron's cell selects its workspace row instead of folding it
        if (TreeView_HitTest(tree, &hit) && (hit.flags & TVHT_ONITEMBUTTON) && itemTag(tree, hit.hItem) < 0) {
            SetFocus(tree);
            TreeView_SelectItem(tree, hit.hItem);
            return 0;
        }
    }
    if ((message == WM_VSCROLL && LOWORD(wParam) != SB_THUMBTRACK) || message == WM_MOUSEWHEEL) {
        const int before = GetScrollPos(tree, SB_VERT);
        const LRESULT result = DefSubclassProc(tree, message, wParam, lParam);
        const int after = GetScrollPos(tree, SB_VERT);
        if (after != before) snapScroll(tree, after > before);
        return result;
    }
    if (message == WM_SIZE) {
        // a resize keeps the old pixels and paints only the uncovered strip, leaving right-edge glyphs and full-row
        // highlights where the old edge was; the double-buffered repaint of the whole tree does not flicker
        const LRESULT result = DefSubclassProc(tree, message, wParam, lParam);
        InvalidateRect(tree, nullptr, FALSE);
        return result;
    }
    if (message == WM_NCDESTROY) {
        if (HIMAGELIST icons = TreeView_SetImageList(tree, nullptr, TVSIL_NORMAL)) ImageList_Destroy(icons);
        RemoveWindowSubclass(tree, treeProcedure, 1);
        RemovePropW(tree, treeIconsProp);
        RemovePropW(tree, treeNoChevronsProp);
        RemovePropW(tree, treeFontProp);
        RemovePropW(tree, treeRowProp);
    }
    return DefSubclassProc(tree, message, wParam, lParam);
}

}  // namespace

extern "C" void *nt_tree_create(void *parent, uint32_t dpi) {
    // Settings' size arrows are an up-down control, registered with the tree's class
    INITCOMMONCONTROLSEX controls{sizeof(controls), ICC_TREEVIEW_CLASSES | ICC_UPDOWN_CLASS};
    InitCommonControlsEx(&controls);
    HWND tree = CreateWindowExW(0, WC_TREEVIEWW, L"", WS_CHILD | WS_VISIBLE | WS_TABSTOP | TVS_HASBUTTONS | TVS_LINESATROOT |
                                    TVS_SHOWSELALWAYS | TVS_FULLROWSELECT | TVS_EDITLABELS | TVS_INFOTIP | TVS_NONEVENHEIGHT,
                                0, 0, 100, 100, static_cast<HWND>(parent), nullptr, GetModuleHandleW(nullptr), nullptr);
    if (!tree) return nullptr;
    SetWindowSubclass(tree, treeProcedure, 1, 0);
    TreeView_SetExtendedStyle(tree, TVS_EX_DOUBLEBUFFER, TVS_EX_DOUBLEBUFFER);
    nt_tree_apply_colors(tree);
    nt_tree_set_dpi(tree, dpi);
    return tree;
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

// iconColumn gives the tree a blank image list as wide as the icon column at `dpi`, or takes it away. Masked, not 32-bit
// alpha: the tree is comctl32 5's, which draws an alpha image list's transparent pixels black.
void iconColumn(HWND tree, UINT dpi) {
    HIMAGELIST list = nullptr;
    if (GetPropW(tree, treeIconsProp)) {
        const int width = MulDiv(iconPixels + iconGap, static_cast<int>(dpi), 96), height = MulDiv(iconPixels, static_cast<int>(dpi), 96);
        list = ImageList_Create(width, height, ILC_COLOR24 | ILC_MASK, 1, 0);
        HDC screen = GetDC(nullptr);
        HDC memory = CreateCompatibleDC(screen);
        HBITMAP blank = CreateCompatibleBitmap(screen, width, height);
        ReleaseDC(nullptr, screen);
        if (list && memory && blank) {
            HGDIOBJ old = SelectObject(memory, blank);
            PatBlt(memory, 0, 0, width, height, BLACKNESS);
            SelectObject(memory, old);
            ImageList_AddMasked(list, blank, RGB(0, 0, 0));
        }
        if (blank) DeleteObject(blank);
        if (memory) DeleteDC(memory);
    }
    if (HIMAGELIST previous = TreeView_SetImageList(tree, list, TVSIL_NORMAL)) ImageList_Destroy(previous);
}

}  // namespace

extern "C" void nt_tree_set_dpi(void *tree, uint32_t dpi) {
    auto window = static_cast<HWND>(tree);
    bool compact = GetPropW(window, L"agtermCompact") != nullptr;
    // before nt_tree_set_metrics: AppSettings' 13 and its Default row, 13 + 15
    setFont(window, dpi, treeMetric(window, treeFontProp, 13));
    // before the height and indent, which a new image list resets
    iconColumn(window, dpi);
    TreeView_SetItemHeight(window, static_cast<int>(treeMetric(window, treeRowProp, 28) * dpi / 96 / rowUnits + 0.5));
    if (!GetPropW(window, L"agtermIndent")) {
        SetPropW(window, L"agtermIndent", reinterpret_cast<HANDLE>(static_cast<intptr_t>(TreeView_GetIndent(window))));
    }
    auto indent = static_cast<int>(reinterpret_cast<intptr_t>(GetPropW(window, L"agtermIndent")));
    // the Mac's Compact takes 4 of its 14-point indent
    TreeView_SetIndent(window, compact ? MulDiv(indent, 10, 14) : indent);
}

extern "C" void nt_tree_set_metrics(void *tree, double font, double row, int32_t compact) {
    auto window = static_cast<HWND>(tree);
    if (!window) return;
    SetPropW(window, treeFontProp, reinterpret_cast<HANDLE>(static_cast<uintptr_t>(font * 16 + 0.5)));
    SetPropW(window, treeRowProp, reinterpret_cast<HANDLE>(static_cast<uintptr_t>(row * 16 + 0.5)));
    if (compact) {
        SetPropW(window, L"agtermCompact", reinterpret_cast<HANDLE>(static_cast<intptr_t>(1)));
    } else {
        RemovePropW(window, L"agtermCompact");
    }
    nt_tree_set_dpi(tree, GetDpiForWindow(window));
}

extern "C" void nt_tree_set_icons(void *tree, int32_t shown) {
    auto window = static_cast<HWND>(tree);
    if (!window || (GetPropW(window, treeIconsProp) != nullptr) == (shown != 0)) return;
    if (shown) {
        SetPropW(window, treeIconsProp, reinterpret_cast<HANDLE>(static_cast<intptr_t>(1)));
    } else {
        RemovePropW(window, treeIconsProp);
    }
    nt_tree_set_dpi(tree, GetDpiForWindow(window));
}

extern "C" void nt_tree_set_chevrons(void *tree, int32_t shown) {
    auto window = static_cast<HWND>(tree);
    if (!window || (GetPropW(window, treeNoChevronsProp) == nullptr) == (shown != 0)) return;
    if (shown) {
        RemovePropW(window, treeNoChevronsProp);
    } else {
        SetPropW(window, treeNoChevronsProp, reinterpret_cast<HANDLE>(static_cast<intptr_t>(1)));
    }
    InvalidateRect(window, nullptr, FALSE);
}

extern "C" void nt_tree_apply_colors(void *tree) {
    auto window = static_cast<HWND>(tree);
    if (!window) return;
    TreeView_SetBkColor(window, nt_chrome_sb_bg());
    TreeView_SetTextColor(window, nt_chrome_sb_text());
    SetWindowTheme(window, nt_chrome_is_dark() ? L"DarkMode_Explorer" : L"Explorer", nullptr);
    InvalidateRect(window, nullptr, TRUE);
}

extern "C" void nt_find_bar_set_dpi(void *bar, uint32_t dpi) { setFont(static_cast<HWND>(bar), dpi); }

namespace {

// A rebuild in progress: whether nt_tree_clear turned redrawing off, and where the user was, to put back after it.
struct Rebuild {
    bool redrawOff;
    int firstVisible, selected;
};
Rebuild rebuild{};

// visibleIndices finds, in one walk of the rows unfolded to view, `first`'s and `second`'s positions (-1 when not
// shown) and the row at position `at`.
HTREEITEM visibleIndices(HWND tree, HTREEITEM first, int *firstIndex, HTREEITEM second, int *secondIndex, int at = -1) {
    *firstIndex = *secondIndex = -1;
    HTREEITEM found = nullptr;
    int index = 0;
    for (HTREEITEM item = TreeView_GetRoot(tree); item; item = TreeView_GetNextVisible(tree, item), index++) {
        if (item == first) *firstIndex = index;
        if (item == second) *secondIndex = index;
        if (index == at) found = item;
        if ((!first || *firstIndex >= 0) && (!second || *secondIndex >= 0) && index >= at) break;
    }
    return found;
}

// fill writes a row's decoration; false when it draws nothing.
COLORREF colorOf(uint32_t rgb) { return RGB((rgb >> 16) & 0xFF, (rgb >> 8) & 0xFF, rgb & 0xFF); }

bool fill(Decoration &decoration, uint16_t icon, int32_t icon_style, const uint16_t *glyph, uint32_t rgb, int32_t blink,
          const uint16_t *info, const uint32_t *runs, int32_t run_count, uint32_t tint_light, uint32_t tint_dark, int32_t tint_parts) {
    const bool hasGlyph = glyph && glyph[0], hasInfo = info && info[0];
    decoration.icon = static_cast<wchar_t>(icon);
    decoration.iconStyle = icon_style;
    decoration.glyph[0] = decoration.info[0] = 0;
    if (hasGlyph) wcsncpy_s(decoration.glyph, reinterpret_cast<const wchar_t *>(glyph), _TRUNCATE);
    if (hasInfo) wcsncpy_s(decoration.info, reinterpret_cast<const wchar_t *>(info), _TRUNCATE);
    // runs past the table's size draw in the last one's style
    decoration.runCount = 0;
    for (int index = 0; hasInfo && runs && index < run_count; ++index) {
        const uint32_t *words = runs + index * 4;
        if (decoration.runCount == maxRuns) {
            decoration.runs[maxRuns - 1].length += static_cast<int>(words[0]);
            continue;
        }
        decoration.runs[decoration.runCount++] = InfoRun{static_cast<int>(words[0]), static_cast<int>(words[1]), colorOf(words[2]), colorOf(words[3])};
    }
    decoration.infoClipped = false;
    decoration.color = RGB((rgb >> 16) & 0xFF, (rgb >> 8) & 0xFF, rgb & 0xFF);
    decoration.blink = hasGlyph && blink != 0;
    decoration.tintLight = RGB((tint_light >> 16) & 0xFF, (tint_light >> 8) & 0xFF, tint_light & 0xFF);
    decoration.tintDark = RGB((tint_dark >> 16) & 0xFF, (tint_dark >> 8) & 0xFF, tint_dark & 0xFF);
    decoration.tintParts = tint_parts;
    decoration.glyphAt = RECT{};
    return icon || hasGlyph || hasInfo || tint_parts;
}

void setLines(HWND tree, HTREEITEM item, int lines) {
    TVITEMEXW change{};
    change.mask = TVIF_INTEGRAL;
    change.hItem = item;
    change.iIntegral = lines;
    SendMessageW(tree, TVM_SETITEMW, 0, reinterpret_cast<LPARAM>(&change));
}

}  // namespace

extern "C" void nt_tree_clear(void *tree) {
    auto window = static_cast<HWND>(tree);
    // WM_SETREDRAW TRUE shows a window, so a hidden sidebar is left as it is
    const bool visible = IsWindowVisible(window);
    rebuild = Rebuild{visible, -1, -1};
    visibleIndices(window, TreeView_GetFirstVisible(window), &rebuild.firstVisible, TreeView_GetSelection(window), &rebuild.selected);
    if (visible) SendMessageW(window, WM_SETREDRAW, FALSE, 0);
    clearDecorations();
    TreeView_DeleteAllItems(window);
}

extern "C" void nt_tree_end_rebuild(void *tree) {
    auto window = static_cast<HWND>(tree);
    HTREEITEM selected = TreeView_GetSelection(window);
    int selectedIndex = -1, unused = -1;
    HTREEITEM first = visibleIndices(window, selected, &selectedIndex, nullptr, &unused, rebuild.firstVisible);
    if (first && rebuild.firstVisible > 0) TreeView_SelectSetFirstVisible(window, first);
    // a selection that moved, a created session's, is brought into view; the same one keeps the user's scroll
    if (selected && selectedIndex != rebuild.selected) TreeView_EnsureVisible(window, selected);
    if (rebuild.redrawOff) {
        SendMessageW(window, WM_SETREDRAW, TRUE, 0);
        InvalidateRect(window, nullptr, FALSE);
    }
    rebuild = Rebuild{};
}

extern "C" void nt_tree_decorate(void *tree, void *item, uint16_t icon, int32_t icon_style, const uint16_t *glyph, uint32_t rgb,
                                 int32_t blink, const uint16_t *info, const uint32_t *runs, int32_t run_count, uint32_t tint_light,
                                 uint32_t tint_dark, int32_t tint_parts) {
    if (decorationCount == maxDecorations) return;
    auto window = static_cast<HWND>(tree);
    const auto handle = static_cast<HTREEITEM>(item);
    Decoration &decoration = decorations[decorationCount];
    if (!fill(decoration, icon, icon_style, glyph, rgb, blink, info, runs, run_count, tint_light, tint_dark, tint_parts)) return;
    const int64_t tag = itemTag(window, handle);
    short *slot = slotOf(tag);
    if (!slot) return;
    decoration.item = handle;
    decoration.tag = tag;
    *slot = static_cast<short>(++decorationCount);
    if (decoration.info[0]) setLines(window, handle, infoRowUnits);
}

extern "C" void nt_tree_update(void *tree, void *item, const uint16_t *text, uint16_t icon, int32_t icon_style, const uint16_t *glyph,
                               uint32_t rgb, int32_t blink, const uint16_t *info, const uint32_t *runs, int32_t run_count,
                               uint32_t tint_light, uint32_t tint_dark, int32_t tint_parts) {
    auto window = static_cast<HWND>(tree);
    const auto handle = static_cast<HTREEITEM>(item);
    if (text) {
        TVITEMW change{};
        change.mask = TVIF_TEXT;
        change.hItem = handle;
        change.pszText = const_cast<wchar_t *>(reinterpret_cast<const wchar_t *>(text));
        SendMessageW(window, TVM_SETITEMW, 0, reinterpret_cast<LPARAM>(&change));
    }
    const int64_t tag = itemTag(window, handle);
    Decoration *found = findDecoration(tag);
    const bool hadInfo = found && found->info[0];
    Decoration next{};
    const bool shows = fill(next, icon, icon_style, glyph, rgb, blink, info, runs, run_count, tint_light, tint_dark, tint_parts);
    short *slot = slotOf(tag);
    if (!found && shows && slot && decorationCount < maxDecorations) {
        found = &decorations[decorationCount];
        *slot = static_cast<short>(++decorationCount);
    }
    // a row that stops drawing keeps its slot, empty, so a status that comes and goes never grows the table
    if (found) {
        next.item = handle;
        next.tag = tag;
        *found = next;
    }
    if (hadInfo != (found && found->info[0])) {
        setLines(window, handle, hadInfo ? rowUnits : infoRowUnits);  // the tree lays out the rows below again and repaints them
        return;
    }
    RECT row{};
    if (TreeView_GetItemRect(window, handle, &row, FALSE)) InvalidateRect(window, &row, FALSE);
}

extern "C" void nt_tree_progress(void *tree, void *item, int32_t state, int32_t percent, const uint16_t *label) {
    auto window = static_cast<HWND>(tree);
    const auto handle = static_cast<HTREEITEM>(item);
    const int64_t tag = itemTag(window, handle);
    if (tag <= 0 || tag > maxTags) return;
    RowProgress &progress = rowProgress[tag];
    progress = RowProgress{state, percent, {}, {}};
    if (label) wcsncpy_s(progress.label, reinterpret_cast<const wchar_t *>(label), _TRUNCATE);
    RECT row{};
    if (TreeView_GetItemRect(window, handle, &row, FALSE)) InvalidateRect(window, &row, FALSE);
}

extern "C" int32_t nt_tree_progress_frame(void *tree, int32_t phase) {
    progressPhase = phase;
    auto window = static_cast<HWND>(tree);
    bool any = false;
    for (int tag = 1; tag <= maxTags; tag++) {
        const RowProgress &progress = rowProgress[tag];
        if (progress.state != 3) continue;
        any = true;
        if (!IsRectEmpty(&progress.at)) InvalidateRect(window, &progress.at, FALSE);
    }
    return any ? 1 : 0;
}

extern "C" int32_t nt_tree_busy(void *tree) {
    auto window = static_cast<HWND>(tree);
    if (!window) return 0;
    int32_t busy = 0;
    // the tree holds the mouse while it tracks a click for a drag start and through a drag; a rebuild then deletes the row
    if (drag.tree == window || GetCapture() == window) busy |= 1;
    if (TreeView_GetEditControl(window)) busy |= 2;
    return busy;
}

extern "C" int32_t nt_tree_blink(void *tree, int32_t level) {
    blinkLevel = level < 0 ? 0 : level > 255 ? 255 : level;
    auto window = static_cast<HWND>(tree);
    bool any = false;
    // a frame repaints only the pulsing glyphs; a whole-tree repaint at the pulse's frame rate costs every row
    for (int index = 0; index < decorationCount; index++) {
        const Decoration &decoration = decorations[index];
        if (!decoration.blink) continue;
        any = true;
        if (!IsRectEmpty(&decoration.glyphAt)) InvalidateRect(window, &decoration.glyphAt, FALSE);
    }
    return any ? 1 : 0;
}

extern "C" int32_t nt_animations_enabled(void) {
    BOOL enabled = TRUE;
    return SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &enabled, 0) && !enabled ? 0 : 1;
}

extern "C" void *nt_tree_add(void *tree, void *parent, const uint16_t *text, int64_t tag, int32_t expanded) {
    TVINSERTSTRUCTW insert{};
    insert.hParent = parent ? static_cast<HTREEITEM>(parent) : TVI_ROOT;
    insert.hInsertAfter = TVI_LAST;
    insert.itemex.mask = TVIF_TEXT | TVIF_PARAM | TVIF_STATE | TVIF_INTEGRAL;
    insert.itemex.pszText = const_cast<wchar_t *>(reinterpret_cast<const wchar_t *>(text));
    insert.itemex.lParam = static_cast<LPARAM>(tag);
    insert.itemex.state = expanded ? TVIS_EXPANDED : 0;
    insert.itemex.stateMask = TVIS_EXPANDED;
    insert.itemex.iIntegral = rowUnits;
    return reinterpret_cast<HTREEITEM>(SendMessageW(static_cast<HWND>(tree), TVM_INSERTITEMW, 0, reinterpret_cast<LPARAM>(&insert)));
}

extern "C" void nt_tree_select(void *tree, void *item) { TreeView_SelectItem(static_cast<HWND>(tree), static_cast<HTREEITEM>(item)); }

extern "C" void nt_tree_mark(void *tree, void *item, int32_t marked) {
    const auto window = static_cast<HWND>(tree);
    const auto handle = static_cast<HTREEITEM>(item);
    if (!handle || (!marked && TreeView_GetSelection(window) == handle)) return;
    const bool shown = (TreeView_GetItemState(window, handle, TVIS_SELECTED) & TVIS_SELECTED) != 0;
    if (shown == (marked != 0)) return;
    TreeView_SetItemState(window, handle, marked ? TVIS_SELECTED : 0, TVIS_SELECTED);
}

extern "C" int32_t nt_tree_selection_changed(intptr_t notification, int64_t *tag) {
    auto header = reinterpret_cast<const NMHDR *>(notification);
    if (header->code != TVN_SELCHANGEDW) return 0;
    auto change = reinterpret_cast<const NMTREEVIEWW *>(notification);
    if (change->action == TVC_UNKNOWN) return 0;  // nt_tree_select or a rebuild, not the user
    *tag = static_cast<int64_t>(change->itemNew.lParam);
    return 1;
}

extern "C" int32_t nt_tree_begin_drag(intptr_t notification, int64_t *tag) {
    auto header = reinterpret_cast<const NMHDR *>(notification);
    if (header->code != TVN_BEGINDRAGW) return 0;
    *tag = reinterpret_cast<const NMTREEVIEWW *>(notification)->itemNew.lParam;
    return 1;
}

extern "C" void nt_tree_drag(void *tree, int64_t tag) {
    auto window = static_cast<HWND>(tree);
    drag = Drag{window, tag, nullptr, -1, 0, 0, GetFocus()};
    SetFocus(window);
    TreeView_SetInsertMarkColor(window, nt_chrome_sb_selected());
    SetCapture(window);
    POINT point{};
    GetCursorPos(&point);
    ScreenToClient(window, &point);
    dragTo(window, point);
}

extern "C" int32_t nt_tree_selection_changing(intptr_t notification, int64_t *tag) {
    auto header = reinterpret_cast<const NMHDR *>(notification);
    if (header->code != TVN_SELCHANGINGW) return 0;
    auto change = reinterpret_cast<const NMTREEVIEWW *>(notification);
    if (change->action == TVC_UNKNOWN || change->itemNew.lParam >= 0) return 0;
    *tag = 0;
    const auto tree = header->hwndFrom;
    // Left from a session reaches its group, which stays put; other keys step over it the same way
    if (change->action != TVC_BYKEYBOARD || !change->itemOld.hItem ||
        TreeView_GetParent(tree, change->itemOld.hItem) == change->itemNew.hItem) return 1;
    RECT from{}, to{};
    TreeView_GetItemRect(tree, change->itemOld.hItem, &from, FALSE);
    TreeView_GetItemRect(tree, change->itemNew.hItem, &to, FALSE);
    const bool down = to.top > from.top;
    for (auto item = change->itemNew.hItem; (item = down ? TreeView_GetNextVisible(tree, item) : TreeView_GetPrevVisible(tree, item));) {
        if (auto next = itemTag(tree, item); next > 0) {
            *tag = next;
            break;
        }
    }
    return 1;
}

extern "C" int32_t nt_track_menu(void *menu, void *owner, int32_t x, int32_t y) {
    // TPM_RETURNCMD puts the command in the BOOL result, which Swift's WinSDK import narrows to Bool
    return TrackPopupMenu(static_cast<HMENU>(menu), TPM_RETURNCMD | TPM_RIGHTBUTTON, x, y, 0, static_cast<HWND>(owner), nullptr);
}

extern "C" intptr_t nt_tree_custom_draw(intptr_t notification, const uint8_t *dimmed, int64_t count) {
    auto draw = reinterpret_cast<NMTVCUSTOMDRAW *>(notification);
    if (draw->nmcd.hdr.code != NM_CUSTOMDRAW) return -1;
    if (draw->nmcd.dwDrawStage == CDDS_PREPAINT) return CDRF_NOTIFYITEMDRAW;
    int64_t tag = static_cast<int64_t>(draw->nmcd.lItemlParam);
    const auto handle = reinterpret_cast<HTREEITEM>(draw->nmcd.dwItemSpec);
    Decoration *found = findDecoration(tag);
    bool dim = tag > 0 && tag <= count && dimmed[tag - 1];
    const bool selected = (TreeView_GetItemState(draw->nmcd.hdr.hwndFrom, handle, TVIS_SELECTED) & TVIS_SELECTED) != 0;
    const COLORREF text = dim ? nt_chrome_sb_dim() : selected ? nt_chrome_sel_text() : nt_chrome_sb_text();
    RowProgress *progress = progressOf(tag);
    const bool hideChevron = tag < 0 && GetPropW(draw->nmcd.hdr.hwndFrom, treeNoChevronsProp);
    if (draw->nmcd.dwDrawStage == CDDS_ITEMPOSTPAINT) {
        // the unthemed tree's plus box gives way to a chevron, or to nothing where Settings hides workspace chevrons
        const bool folds = TreeView_GetChild(draw->nmcd.hdr.hwndFrom, handle) != nullptr;
        if (folds || hideChevron) coverButton(draw->nmcd.hdr.hwndFrom, draw->nmcd.hdc, handle);
        Decoration plain{};
        drawDecoration(draw, handle, found ? *found : plain, text, folds && !hideChevron);
        if (progress) drawProgress(draw, handle, *progress);
        return CDRF_DODEFAULT;
    }
    if (draw->nmcd.dwDrawStage != CDDS_ITEMPREPAINT) return CDRF_DODEFAULT;
    draw->clrText = text;
    draw->clrTextBk = nt_chrome_sb_bg();
    // the unthemed tree paints its selection in the light system colors unless the state is taken away
    if (draw->nmcd.uItemState & CDIS_SELECTED) {
        draw->clrTextBk = nt_chrome_sb_highlight();
        draw->nmcd.uItemState &= ~(CDIS_SELECTED | CDIS_FOCUS);
    }
    // the post-paint pass draws every title through DirectWrite, for color emoji, over a label in the background color
    draw->clrText = draw->clrTextBk;
    return CDRF_NOTIFYPOSTPAINT;
}

extern "C" int32_t nt_tree_infotip(intptr_t notification) {
    auto tip = reinterpret_cast<NMTVGETINFOTIPW *>(notification);
    if (tip->hdr.code != TVN_GETINFOTIPW) return 0;
    const RowProgress *progress = progressOf(tip->lParam);
    const Decoration *decoration = findDecoration(tip->lParam);
    const wchar_t *info = decoration && decoration->info[0] && decoration->infoClipped ? decoration->info : nullptr;
    if ((!progress && !info) || !tip->pszText || tip->cchTextMax <= 0) return 1;
    wchar_t title[512] = {};
    TVITEMW item{};
    item.mask = TVIF_TEXT;
    item.hItem = tip->hItem;
    item.pszText = title;
    item.cchTextMax = 512;
    SendMessageW(tip->hdr.hwndFrom, TVM_GETITEMW, 0, reinterpret_cast<LPARAM>(&item));
    _snwprintf_s(tip->pszText, tip->cchTextMax, _TRUNCATE, L"%s%s%s%s%s", title, info ? L"\n" : L"", info ? info : L"",
                 progress ? L"\n" : L"", progress ? progress->label : L"");
    return 1;
}

extern "C" int64_t nt_tree_item_at(void *tree, int32_t *x, int32_t *y) {
    auto window = static_cast<HWND>(tree);
    TVITEMW item{};
    item.mask = TVIF_PARAM;
    if (*x == -1 && *y == -1) {  // from the keyboard: at the selected item
        item.hItem = TreeView_GetSelection(window);
        RECT rect{};
        if (!item.hItem || !TreeView_GetItemRect(window, item.hItem, &rect, TRUE)) return 0;
        POINT corner{rect.left, rect.bottom};
        ClientToScreen(window, &corner);
        *x = corner.x;
        *y = corner.y;
    } else {
        TVHITTESTINFO hit{};
        hit.pt = {*x, *y};
        ScreenToClient(window, &hit.pt);
        item.hItem = TreeView_HitTest(window, &hit);
        if (!item.hItem) return 0;
    }
    return itemTag(window, item.hItem);
}

namespace {

LRESULT CALLBACK findBarProcedure(HWND edit, UINT message, WPARAM wParam, LPARAM lParam, UINT_PTR, DWORD_PTR) {
    if (message == WM_KEYDOWN && (wParam == VK_RETURN || wParam == VK_ESCAPE)) {
        bool shift = GetKeyState(VK_SHIFT) < 0;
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
    SendMessageW(edit, EM_SETCUEBANNER, TRUE, reinterpret_cast<LPARAM>(L"Find"));
    setFont(edit, dpi);
    return edit;
}

extern "C" int32_t nt_tree_label_edit(intptr_t notification, int64_t *tag, uint16_t *text, int32_t capacity) {
    auto header = reinterpret_cast<const NMHDR *>(notification);
    if (header->code != TVN_BEGINLABELEDITW && header->code != TVN_ENDLABELEDITW) return 0;
    auto edit = reinterpret_cast<const NMTVDISPINFOW *>(notification);
    *tag = static_cast<int64_t>(edit->item.lParam);
    if (header->code == TVN_BEGINLABELEDITW) return 1;
    if (!edit->item.pszText) return 3;
    if (text && capacity > 0) {
        size_t count = wcslen(edit->item.pszText);
        if (count > static_cast<size_t>(capacity - 1)) count = static_cast<size_t>(capacity - 1);
        memcpy(text, edit->item.pszText, count * sizeof(wchar_t));
        text[count] = 0;
    }
    return 2;
}

extern "C" int32_t nt_tree_expanded(intptr_t notification, int64_t *tag, int32_t *expanded) {
    auto header = reinterpret_cast<const NMHDR *>(notification);
    if (header->code != TVN_ITEMEXPANDEDW) return 0;
    auto change = reinterpret_cast<const NMTREEVIEWW *>(notification);
    *tag = static_cast<int64_t>(change->itemNew.lParam);
    *expanded = (change->action & TVE_EXPAND) != 0;
    return 1;
}

extern "C" void nt_tree_edit(void *tree, void *item) {
    SetFocus(static_cast<HWND>(tree));
    TreeView_EditLabel(static_cast<HWND>(tree), static_cast<HTREEITEM>(item));
}

extern "C" void nt_tree_set_edit_text(void *tree, const uint16_t *text) {
    if (HWND edit = TreeView_GetEditControl(static_cast<HWND>(tree))) {
        SetWindowTextW(edit, reinterpret_cast<const wchar_t *>(text));
        SendMessageW(edit, EM_SETSEL, 0, -1);
    }
}

// see NativeShim.cpp: the shim stays clear of the MSVC STL
#ifdef _YVALS_CORE_H_
#error "NativeShim must not include the MSVC STL"
#endif

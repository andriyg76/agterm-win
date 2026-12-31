#include "NativeShim.h"
#include "NativeStrings.h"
#include "NativeDraw.h"

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <wchar.h>

// The dashboard's cards as upstream's DashboardView draws them, on the window's own surface under the bar: the
// terminals are child windows placed inside each card, so only the frame, the chip and a cover are drawn here.

namespace {

struct Fonts {
    uint32_t dpi = 0;
    HFONT chip = nullptr, kind = nullptr, detail = nullptr;
};
Fonts fonts;

HFONT font(int pixels, uint32_t dpi, int weight) {
    return CreateFontW(-MulDiv(pixels, static_cast<int>(dpi), 96), 0, 0, 0, weight, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
                       OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, L"Segoe UI");
}

// loadFonts makes the fonts for `dpi`, so a window moved to another monitor's scale gets them made again
void loadFonts(uint32_t dpi) {
    if (fonts.dpi == dpi) return;
    if (fonts.chip) DeleteObject(fonts.chip);
    if (fonts.kind) DeleteObject(fonts.kind);
    if (fonts.detail) DeleteObject(fonts.detail);
    fonts = {dpi, font(12, dpi, FW_NORMAL), font(13, dpi, FW_SEMIBOLD), font(12, dpi, FW_NORMAL)};
}

COLORREF ref(uint32_t rgb) { return RGB((rgb >> 16) & 0xFF, (rgb >> 8) & 0xFF, rgb & 0xFF); }

const wchar_t *wide(const uint16_t *text) { return reinterpret_cast<const wchar_t *>(text); }

// cover draws upstream's DashboardOverlayCover centred in `card`: an icon, what covers the pane, a page's title and its
// source
void cover(HWND window, HDC dc, const RECT &card, uint32_t dpi, const nt_dashboard_card &entry, COLORREF foreground,
           COLORREF background) {
    auto px = [dpi](int value) { return MulDiv(value, static_cast<int>(dpi), 96); };
    const UINT line = DT_CENTER | DT_SINGLELINE | DT_NOPREFIX;
    const int icon = px(32), kind = px(20), detail = px(18), gap = px(6);
    const bool titled = entry.cover == 1 && entry.cover_title && entry.cover_title[0];
    const bool sourced = entry.cover_source && entry.cover_source[0];
    const int height = icon + gap + kind + (sourced ? detail : 0) + (titled ? detail : 0);
    RECT row{card.left + px(12), (card.top + card.bottom - height) / 2, card.right - px(12), 0};
    if (row.right <= row.left) return;
    const wchar_t glyph[2] = {static_cast<wchar_t>(entry.cover == 1 ? 0xE8A5 : 0xE756), 0};  // Document, CommandPrompt
    row.bottom = row.top + icon;
    draw::label(dc, draw::glyphs(window, 24), foreground, glyph, row, line | DT_VCENTER);
    row.top = row.bottom + gap;
    row.bottom = row.top + kind;
    draw::label(dc, fonts.kind, foreground, entry.cover == 1 ? nt::text("shim.htmlOverlay", L"HTML overlay") : nt::text("shim.programOverlay", L"Program overlay"), row, line | DT_VCENTER);
    // a page's title first, then its source dimmed under it (upstream cc06e1871); untitled, the source alone in full
    if (titled) {
        row.top = row.bottom;
        row.bottom = row.top + detail;
        draw::label(dc, fonts.detail, foreground, wide(entry.cover_title), row, line | DT_VCENTER | DT_END_ELLIPSIS);
    }
    if (sourced) {
        row.top = row.bottom;
        row.bottom = row.top + detail;
        draw::label(dc, fonts.detail, titled ? draw::mix(background, foreground, 0.55) : foreground, wide(entry.cover_source), row,
                    line | DT_VCENTER | DT_PATH_ELLIPSIS);
    }
}

}  // namespace

namespace dashboard {

// paint draws the backdrop and the cards over `dirty`, client pixels below the title bar, through a bitmap of that
// size: a pulsing chip repaints only itself, so a frame stays cheap however large the window.
void paint(HWND window, HDC dc, const RECT &dirty, uint32_t dpi, const nt_dashboard &dashboard) {
    const int width = dirty.right - dirty.left, height = dirty.bottom - dirty.top;
    if (width <= 0 || height <= 0) return;
    loadFonts(dpi);
    HDC memory = CreateCompatibleDC(dc);
    HBITMAP bitmap = CreateCompatibleBitmap(dc, width, height);
    HGDIOBJ previous = SelectObject(memory, bitmap);
    auto local = [&dirty](RECT rect) {
        OffsetRect(&rect, -dirty.left, -dirty.top);
        return rect;
    };
    auto touches = [&dirty](const RECT &rect) {
        RECT overlap;
        return IntersectRect(&overlap, &rect, &dirty) != FALSE;
    };
    const COLORREF background = ref(dashboard.background), foreground = ref(dashboard.foreground), border = ref(dashboard.border);
    const RECT area{0, 0, width, height};
    {
        draw::Painter painter(memory, area);
        painter.fill(area, background);
        for (int32_t index = 0; index < dashboard.count; ++index) {
            const nt_dashboard_card &card = dashboard.cards[index];
            const RECT frame{card.left, card.top, card.right, card.bottom};
            if (touches(frame)) {
                // the 1 px border is a hairline at every scale; the ring scales
                if (card.highlighted) painter.round(local(frame), dashboard.radius, background, foreground, dashboard.ring);
                else painter.round(local(frame), dashboard.radius, background, border, 1);
            }
            const RECT chip{card.chip_left, card.chip_top, card.chip_right, card.chip_bottom};
            if (chip.right > chip.left && touches(chip)) {
                painter.round(local(chip), (chip.bottom - chip.top) / 2.0f, ref(card.chip_fill), 0, 0);
            }
        }
    }
    SetBkMode(memory, TRANSPARENT);
    for (int32_t index = 0; index < dashboard.count; ++index) {
        const nt_dashboard_card &card = dashboard.cards[index];
        const RECT frame{card.left, card.top, card.right, card.bottom};
        if (card.cover && touches(frame)) cover(window, memory, local(frame), dpi, card, foreground, background);
        const RECT chip{card.chip_left, card.chip_top, card.chip_right, card.chip_bottom};
        if (chip.right > chip.left && card.chip_label && touches(chip)) {
            draw::label(memory, fonts.chip, ref(card.chip_text), wide(card.chip_label), local(chip),
                        DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS);
        }
    }
    BitBlt(dc, dirty.left, dirty.top, width, height, memory, 0, 0, SRCCOPY);
    SelectObject(memory, previous);
    DeleteObject(bitmap);
    DeleteDC(memory);
}

}  // namespace dashboard

extern "C" int32_t nt_dashboard_text_width(uint32_t dpi, const uint16_t *text) {
    if (!text) return 0;
    loadFonts(dpi);
    HDC screen = GetDC(nullptr);
    HGDIOBJ previous = SelectObject(screen, fonts.chip);
    SIZE extent{};
    GetTextExtentPoint32W(screen, wide(text), static_cast<int>(wcslen(wide(text))), &extent);
    SelectObject(screen, previous);
    ReleaseDC(nullptr, screen);
    return extent.cx;
}

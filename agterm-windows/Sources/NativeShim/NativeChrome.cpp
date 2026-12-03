#include "NativeShim.h"

#define WIN32_LEAN_AND_MEAN
#include <windows.h>

namespace {

struct Palette {
    COLORREF chromeBg = RGB(0x25, 0x25, 0x26);
    COLORREF chromeText = RGB(0xCC, 0xCC, 0xCC);
    COLORREF chromeDim = RGB(0x80, 0x80, 0x80);
    COLORREF chromeAccent = RGB(0x26, 0x4F, 0x78);
    COLORREF chromeBorder = RGB(0x45, 0x45, 0x46);
    COLORREF sbBg = RGB(0x25, 0x25, 0x26);
    COLORREF sbActiveText = RGB(0xCC, 0xCC, 0xCC);
    COLORREF sbHeaderText = RGB(0xAA, 0xAA, 0xAA);
    COLORREF sbDim = RGB(0x80, 0x80, 0x80);
    COLORREF sbHighlight = RGB(0x3A, 0x3A, 0x3C);
    COLORREF palBg = RGB(0x2D, 0x2D, 0x30);
    COLORREF palBorder = RGB(0x45, 0x45, 0x46);
    COLORREF palSel = RGB(0x26, 0x4F, 0x78);
    COLORREF titleHover = RGB(0x3D, 0x3D, 0x3E);
    COLORREF titlePressed = RGB(0x4A, 0x4A, 0x4B);
    COLORREF closeHover = RGB(0xC4, 0x2B, 0x1C);
    COLORREF closePressed = RGB(0x9F, 0x22, 0x16);
    COLORREF titleInactive = RGB(0x80, 0x80, 0x80);
    COLORREF titleDisabled = RGB(0x6E, 0x6E, 0x6E);
    COLORREF clientBg = RGB(0x25, 0x25, 0x26);
    COLORREF selText = RGB(0xCC, 0xCC, 0xCC);
    int isDark = 1;
} chrome, frame;

COLORREF toColor(uint32_t rgb) { return RGB((rgb >> 16) & 0xFF, (rgb >> 8) & 0xFF, rgb & 0xFF); }

void assign(Palette &into, const nt_chrome_palette *palette) {
    into.chromeBg = toColor(palette->chrome_bg);
    into.chromeText = toColor(palette->chrome_text);
    into.chromeDim = toColor(palette->chrome_dim);
    into.chromeAccent = toColor(palette->chrome_accent);
    into.chromeBorder = toColor(palette->chrome_border);
    into.sbBg = toColor(palette->sb_bg);
    into.sbActiveText = toColor(palette->sb_active_text);
    into.sbHeaderText = toColor(palette->sb_header_text);
    into.sbDim = toColor(palette->sb_dim);
    into.sbHighlight = toColor(palette->sb_highlight);
    into.palBg = toColor(palette->pal_bg);
    into.palBorder = toColor(palette->pal_border);
    into.palSel = toColor(palette->pal_sel);
    into.titleHover = toColor(palette->title_hover);
    into.titlePressed = toColor(palette->title_pressed);
    into.closeHover = toColor(palette->close_hover);
    into.closePressed = toColor(palette->close_pressed);
    into.titleInactive = toColor(palette->title_inactive);
    into.titleDisabled = toColor(palette->title_disabled);
    into.clientBg = toColor(palette->client_bg);
    into.selText = toColor(palette->sel_text);
    into.isDark = palette->is_dark;
}

}  // namespace

extern "C" void nt_set_chrome_colors(const nt_chrome_palette *palette) {
    if (palette) assign(chrome, palette);
}

// the title bar, the frame and the sidebar footer, which Always dark terminal and title bar keeps apart from the rest
extern "C" void nt_set_frame_colors(const nt_chrome_palette *palette) {
    if (palette) assign(frame, palette);
}

COLORREF nt_chrome_title_bg() { return frame.chromeBg; }
COLORREF nt_chrome_title_text() { return frame.chromeText; }
COLORREF nt_chrome_title_glyph(int active, int disabled) {
    if (disabled) return frame.titleDisabled;
    return active ? frame.chromeText : frame.titleInactive;
}
COLORREF nt_chrome_title_hover(int close) {
    if (close == 2) return frame.closeHover;
    return frame.titleHover;
}
COLORREF nt_chrome_title_pressed(int close) {
    if (close == 2) return frame.closePressed;
    return frame.titlePressed;
}
COLORREF nt_chrome_surface_bg() { return chrome.chromeBg; }
COLORREF nt_frame_footer_bg() { return frame.sbBg; }
COLORREF nt_frame_footer_highlight() { return frame.sbHighlight; }
COLORREF nt_frame_footer_text() { return frame.sbActiveText; }
COLORREF nt_frame_footer_dim() { return frame.sbDim; }
COLORREF nt_frame_footer_selected() { return frame.chromeAccent; }
COLORREF nt_frame_footer_sel_text() { return frame.selText; }
COLORREF nt_chrome_client_bg() { return chrome.clientBg; }
COLORREF nt_chrome_pal_bg() { return chrome.palBg; }
COLORREF nt_chrome_pal_border() { return chrome.palBorder; }
COLORREF nt_chrome_pal_sel() { return chrome.palSel; }
COLORREF nt_chrome_pal_text() { return chrome.chromeText; }
COLORREF nt_chrome_pal_dim() { return chrome.chromeDim; }
COLORREF nt_chrome_pal_disabled() { return chrome.titleDisabled; }
COLORREF nt_chrome_sb_bg() { return chrome.sbBg; }
COLORREF nt_chrome_sb_text() { return chrome.sbActiveText; }
COLORREF nt_chrome_sb_dim() { return chrome.sbDim; }
COLORREF nt_chrome_sb_selected() { return chrome.chromeAccent; }
COLORREF nt_chrome_sb_highlight() { return chrome.sbHighlight; }
COLORREF nt_chrome_accent() { return chrome.chromeAccent; }
COLORREF nt_chrome_sel_text() { return chrome.selText; }
int32_t nt_chrome_is_dark() { return chrome.isDark; }
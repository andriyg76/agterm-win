#include "NativeShim.h"
#include "NativeDraw.h"

namespace {

// the strip's text font for one DPI at a time, recreated when a frame paints at another
HFONT textFont(uint32_t dpi) {
    static uint32_t cachedDpi = 0;
    static HFONT font = nullptr;
    if (font && cachedDpi == dpi) return font;
    if (font) DeleteObject(font);
    cachedDpi = dpi;
    font = CreateFontW(-MulDiv(12, static_cast<int>(dpi), 96), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
                       OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, L"Segoe UI");
    return font;
}

int textWidth(HDC dc, const wchar_t *text) {
    SIZE size{};
    GetTextExtentPoint32W(dc, text, lstrlenW(text), &size);
    return size.cx;
}

// label draws the identity and, after a dim dot, the title, centred in `area`; the identity keeps its width first and
// gives up the middle of its text, the title its end. With `title_first` the title comes first in the text color and the
// identity after it dimmed, still keeping its width first.
void label(HDC dc, const nt_page_strip &strip, RECT area) {
    auto identity = reinterpret_cast<const wchar_t *>(strip.identity);
    auto title = reinterpret_cast<const wchar_t *>(strip.title);
    if (!identity || area.right <= area.left) return;
    const wchar_t *dot = L" · ";
    const int available = area.right - area.left;
    const int identityWidth = textWidth(dc, identity);
    const int dotWidth = title ? textWidth(dc, dot) : 0;
    const int titleWidth = title ? textWidth(dc, title) : 0;
    int shownIdentity = identityWidth < available ? identityWidth : available;
    int shownTitle = title ? available - shownIdentity - dotWidth : 0;
    if (shownTitle > titleWidth) shownTitle = titleWidth;
    const bool withTitle = shownTitle > dotWidth;
    const int total = shownIdentity + (withTitle ? dotWidth + shownTitle : 0);
    int left = area.left + (available - total) / 2;
    const UINT line = DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX;
    auto identityPart = [&](COLORREF color) {
        SetTextColor(dc, color);
        RECT rect{left, area.top, left + shownIdentity, area.bottom};
        DrawTextW(dc, identity, -1, &rect, line | DT_LEFT | (shownIdentity < identityWidth ? DT_PATH_ELLIPSIS : 0));
        left += shownIdentity;
    };
    auto titlePart = [&](COLORREF color) {
        SetTextColor(dc, color);
        RECT rect{left, area.top, left + shownTitle, area.bottom};
        DrawTextW(dc, title, -1, &rect, line | DT_LEFT | DT_END_ELLIPSIS);
        left += shownTitle;
    };
    auto dotPart = [&] {
        SetTextColor(dc, strip.separator);
        RECT rect{left, area.top, left + dotWidth, area.bottom};
        DrawTextW(dc, dot, -1, &rect, line | DT_LEFT);
        left += dotWidth;
    };
    if (!withTitle) return identityPart(strip.text);
    if (strip.title_first) {
        titlePart(strip.text);
        dotPart();
        identityPart(strip.title_color);
    } else {
        identityPart(strip.text);
        dotPart();
        titlePart(strip.title_color);
    }
}

}  // namespace

extern "C" void nt_page_frame_paint(void *window, uint32_t dpi, int32_t inset, uint32_t border, const nt_page_strip *strip) {
    auto hwnd = static_cast<HWND>(window);
    PAINTSTRUCT paint;
    HDC dc = BeginPaint(hwnd, &paint);
    RECT client;
    GetClientRect(hwnd, &client);
    if (client.right > 0 && client.bottom > 0) {
        HDC memory = CreateCompatibleDC(dc);
        HBITMAP bitmap = CreateCompatibleBitmap(dc, client.right, client.bottom);
        HGDIOBJ previousBitmap = SelectObject(memory, bitmap);
        const RECT band{inset, inset, client.right - inset, strip ? inset + strip->height : inset};
        {
            draw::Painter painter(memory, client);
            painter.fill(client, border);
            if (strip) {
                painter.fill(band, strip->background);
                painter.fill(RECT{band.left, band.bottom - 1, band.right, band.bottom}, strip->rule);
                const float radius = static_cast<float>(MulDiv(5, static_cast<int>(dpi), 96));
                for (int32_t i = 0; i < strip->button_count; ++i) {
                    const nt_page_strip_button &button = strip->buttons[i];
                    const RECT face{inset + button.left, inset + strip->button_top, inset + button.right, inset + strip->button_bottom};
                    if (button.fill != NT_STRIP_NO_FILL) painter.round(face, radius, button.fill, 0, 0);
                    if (button.state) painter.round(face, radius, button.state == 2 ? strip->pressed : strip->hover, 0, 0);
                }
            }
        }
        if (strip) {
            SetBkMode(memory, TRANSPARENT);
            HGDIOBJ previousFont = SelectObject(memory, textFont(dpi));
            label(memory, *strip, RECT{inset + strip->label_left, band.top, inset + strip->label_right, band.bottom - 1});
            HFONT glyphs = draw::glyphs(hwnd, 10);
            for (int32_t i = 0; i < strip->button_count; ++i) {
                const nt_page_strip_button &button = strip->buttons[i];
                const RECT face{inset + button.left, inset + strip->button_top, inset + button.right, inset + strip->button_bottom};
                if (button.text) {
                    draw::label(memory, textFont(dpi), button.color, reinterpret_cast<const wchar_t *>(button.text), face,
                                DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX);
                    continue;
                }
                const wchar_t character[2] = {static_cast<wchar_t>(button.glyph), 0};
                draw::label(memory, glyphs, button.color, character, face, DT_CENTER | DT_VCENTER | DT_SINGLELINE);
            }
            SelectObject(memory, previousFont);
        }
        BitBlt(dc, 0, 0, client.right, client.bottom, memory, 0, 0, SRCCOPY);
        SelectObject(memory, previousBitmap);
        DeleteObject(bitmap);
        DeleteDC(memory);
    }
    EndPaint(hwnd, &paint);
}

extern "C" int32_t nt_page_strip_text_width(uint32_t dpi, const uint16_t *text) {
    if (!text) return 0;
    HDC dc = GetDC(nullptr);
    HGDIOBJ previous = SelectObject(dc, textFont(dpi));
    const int width = textWidth(dc, reinterpret_cast<const wchar_t *>(text));
    SelectObject(dc, previous);
    ReleaseDC(nullptr, dc);
    return width;
}

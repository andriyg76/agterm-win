#pragma once

// Shim-internal drawing shared by the cards, Settings and the palettes (docs/plans/20261202-windows-modern-ui.md).
// Outside include/ so Swift never imports it.

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <d2d1.h>

namespace draw {

COLORREF mix(COLORREF a, COLORREF b, double t);
double luminance(COLORREF color);
int scaled(HWND window, int value);

// Colors is the chrome palette as controls sitting on `background` take it.
struct Colors {
    COLORREF background, text, dim, disabled, field, border, accent, accentText, neutral, neutralHot, neutralPressed;
};
Colors colors(COLORREF background);

// Painter fills and rounds shapes through Direct2D for antialiased corners, GDI when Direct2D is missing. Text is drawn
// with GDI after end(): GDI must not draw between BeginDraw and EndDraw.
class Painter {
public:
    Painter(HDC dc, const RECT &bounds);
    Painter(const Painter &) = delete;
    Painter &operator=(const Painter &) = delete;
    ~Painter();
    void fill(const RECT &rect, COLORREF color);
    // round fills `rect` and strokes it `width` pixels wide inside its edge; a zero width only fills
    void round(const RECT &rect, float radius, COLORREF color, COLORREF stroke, float width);
    void end();

private:
    D2D1_RECT_F local(const RECT &rect, float inset) const;
    HDC dc;
    RECT bounds;
    ID2D1DCRenderTarget *target = nullptr;
    ID2D1SolidColorBrush *brush = nullptr;
};

void label(HDC dc, HFONT font, COLORREF color, const wchar_t *text, RECT rect, UINT format);
// glyphs is Segoe MDL2 Assets at `pixels` for `window`'s DPI, kept for the process
HFONT glyphs(HWND window, int pixels);
bool showsFocus(HWND window);

// The controls as the cards draw them, each filling its whole client rectangle over `background`.
// a destructive button takes the ask panel's red: its label at rest, its fill while it is the default
void pushButton(HWND button, HDC dc, COLORREF background, bool hot, bool pressed, bool focused, bool primary, HFONT font,
                bool destructive = false);
void checkBox(HWND box, HDC dc, COLORREF background, bool hot, HFONT font);
void radio(HWND box, HDC dc, COLORREF background, bool hot, HFONT font);
void comboBox(HWND combo, HDC dc, COLORREF background, bool hot, HFONT font);
// toggle draws a check box as a switch: its label on the left, the switch at its right edge
void toggle(HWND box, HDC dc, COLORREF background, bool hot, HFONT font);
// spinButtons draws an up-down as two buttons side by side, lower on the left; `hot` and `pressed` are the half under
// the mouse and the one held, -1 for none
void spinButtons(HWND spin, HDC dc, COLORREF background, int hot, int pressed);
// field paints the rounded frame of an Edit or ListBox whose own border is gone, `frame` being the child inflated
void field(Painter &painter, HWND child, const RECT &frame, const Colors &colors);

}  // namespace draw

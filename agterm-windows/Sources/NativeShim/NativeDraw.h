#pragma once

// Shim-internal drawing shared by the cards, Settings and the palettes (docs/plans/20261202-windows-modern-ui.md).
// Outside include/ so Swift never imports it.

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <d2d1.h>
#include <dwrite.h>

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
    // ring strokes a rounded rectangle and leaves its inside as it is
    void ring(const RECT &rect, float radius, COLORREF stroke, float width);
    // text draws `layout` from `x`, `y` in `color`, color emoji in their own colors; a range takes another color through
    // a drawing effect set to brush(). False when Direct2D is missing, for the caller's GDI fallback.
    bool text(IDWriteTextLayout *layout, float x, float y, COLORREF color);
    // brush is a solid brush of the painter's, released at end()
    IUnknown *brush(COLORREF color);
    // symbol draws `code`, a Segoe icon or a status character, as the Mac's SF Symbol in a square centered in `box`;
    // false when it has no drawing for `code` or Direct2D is missing, for the caller's glyph
    bool symbol(UINT32 code, const RECT &box, COLORREF color, COLORREF behind);
    // cloud draws a remote session's cloud as symbol() does, or a relayed one's twin cloud; `filled` for a flagged one,
    // `bold` for a split one, `slashed` for one offline. False when Direct2D is missing.
    bool cloud(const RECT &box, COLORREF color, COLORREF behind, bool twin, bool filled, bool bold, bool slashed);
    void end();

private:
    D2D1_RECT_F local(const RECT &rect, float inset) const;
    HDC dc;
    RECT bounds;
    ID2D1DCRenderTarget *target = nullptr;
    ID2D1SolidColorBrush *solid = nullptr;
    ID2D1SolidColorBrush *effects[16] = {};
    int effectCount = 0;
};

// writer is the process's DirectWrite factory, null when DirectWrite is missing
IDWriteFactory *writer();

void label(HDC dc, HFONT font, COLORREF color, const wchar_t *text, RECT rect, UINT format);
// iconFace is Segoe Fluent Icons, Windows 11's icon font, else Windows 10's Segoe MDL2 Assets: the two share code points
const wchar_t *iconFace();
// glyphs is iconFace() at `pixels` for `window`'s DPI, kept for the process
HFONT glyphs(HWND window, int pixels);
bool showsFocus(HWND window);

// The controls as the cards draw them, each filling its whole client rectangle over `background`.
// a destructive button takes the ask panel's red: its label at rest, its fill while it is the default
void pushButton(HWND button, HDC dc, COLORREF background, bool hot, bool pressed, bool focused, bool primary, HFONT font,
                bool destructive = false);
void checkBox(HWND box, HDC dc, COLORREF background, bool hot, HFONT font);
void radio(HWND box, HDC dc, COLORREF background, bool hot, HFONT font);
// comboBox also draws an editable combo (CBS_DROPDOWN) around its edit, which paints its own text; the combo then needs
// WS_CLIPCHILDREN, or its repaint covers the edit
void comboBox(HWND combo, HDC dc, COLORREF background, bool hot, HFONT font);
// toggle draws a check box as a switch: its label on the left, the switch at its right edge
void toggle(HWND box, HDC dc, COLORREF background, bool hot, HFONT font);
// spinButtons draws an up-down as two buttons side by side, lower on the left; `hot` and `pressed` are the half under
// the mouse and the one held, -1 for none
void spinButtons(HWND spin, HDC dc, COLORREF background, int hot, int pressed);
// field paints the rounded frame of an Edit or ListBox whose own border is gone, `frame` being the child inflated
void field(Painter &painter, HWND child, const RECT &frame, const Colors &colors);

}  // namespace draw

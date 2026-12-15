#include "NativeDraw.h"
#include "NativeChrome.h"

#include <commctrl.h>
#include <wchar.h>

namespace draw {

namespace {

ID2D1Factory *factory() {
    static ID2D1Factory *made = [] {
        ID2D1Factory *created = nullptr;
        return SUCCEEDED(D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, &created)) ? created : nullptr;
    }();
    return made;
}

// one render target for every control: all of them paint on the UI thread, one at a time
ID2D1DCRenderTarget *sharedTarget = nullptr;

D2D1_COLOR_F d2dColor(COLORREF color) { return D2D1::ColorF(GetRValue(color) / 255.f, GetGValue(color) / 255.f, GetBValue(color) / 255.f); }

int windowText(HWND window, wchar_t *text, int capacity) {
    text[0] = 0;
    return GetWindowTextW(window, text, capacity);
}

}  // namespace

IDWriteFactory *writer() {
    static IDWriteFactory *made = [] {
        IUnknown *created = nullptr;
        return SUCCEEDED(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory), &created))
                   ? static_cast<IDWriteFactory *>(created) : nullptr;
    }();
    return made;
}

COLORREF mix(COLORREF a, COLORREF b, double t) {
    auto channel = [t](int x, int y) { return static_cast<int>(x + (y - x) * t + 0.5); };
    return RGB(channel(GetRValue(a), GetRValue(b)), channel(GetGValue(a), GetGValue(b)), channel(GetBValue(a), GetBValue(b)));
}

double luminance(COLORREF color) { return (0.299 * GetRValue(color) + 0.587 * GetGValue(color) + 0.114 * GetBValue(color)) / 255; }

int scaled(HWND window, int value) { return MulDiv(value, static_cast<int>(GetDpiForWindow(window)), 96); }

Colors colors(COLORREF background) {
    bool dark = nt_chrome_is_dark();
    const COLORREF white = RGB(0xFF, 0xFF, 0xFF);
    Colors result{};
    result.background = background;
    result.text = nt_chrome_pal_text();
    result.dim = nt_chrome_pal_dim();
    result.disabled = nt_chrome_pal_disabled();
    result.field = dark ? mix(background, result.text, 0.07) : mix(background, white, 0.7);
    result.border = mix(background, result.text, dark ? 0.16 : 0.18);
    result.neutral = dark ? mix(background, result.text, 0.10) : mix(background, white, 0.7);
    result.neutralHot = dark ? mix(background, result.text, 0.15) : mix(background, result.text, 0.04);
    result.neutralPressed = dark ? mix(background, result.text, 0.07) : mix(background, result.text, 0.08);
    result.accent = nt_chrome_accent();
    result.accentText = luminance(result.accent) > 0.6 ? RGB(0, 0, 0) : white;
    return result;
}

Painter::Painter(HDC context, const RECT &area) : dc(context), bounds(area) {
    if (!sharedTarget && factory()) {
        auto properties = D2D1::RenderTargetProperties(D2D1_RENDER_TARGET_TYPE_DEFAULT,
                                                       D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_IGNORE), 96, 96);
        factory()->CreateDCRenderTarget(&properties, &sharedTarget);
    }
    if (sharedTarget && SUCCEEDED(sharedTarget->BindDC(dc, &bounds)) && SUCCEEDED(sharedTarget->CreateSolidColorBrush(d2dColor(0), &solid))) {
        target = sharedTarget;
        target->BeginDraw();
    }
}

Painter::~Painter() { end(); }

D2D1_RECT_F Painter::local(const RECT &rect, float inset) const {
    return D2D1::RectF(rect.left - bounds.left + inset, rect.top - bounds.top + inset, rect.right - bounds.left - inset,
                       rect.bottom - bounds.top - inset);
}

void Painter::fill(const RECT &rect, COLORREF color) {
    if (target) {
        solid->SetColor(d2dColor(color));
        target->FillRectangle(local(rect, 0), solid);
        return;
    }
    HBRUSH solid = CreateSolidBrush(color);
    FillRect(dc, &rect, solid);
    DeleteObject(solid);
}

void Painter::round(const RECT &rect, float radius, COLORREF color, COLORREF stroke, float width) {
    if (target) {
        D2D1_ROUNDED_RECT shape = D2D1::RoundedRect(local(rect, width / 2), radius, radius);
        solid->SetColor(d2dColor(color));
        target->FillRoundedRectangle(shape, solid);
        if (width > 0) {
            solid->SetColor(d2dColor(stroke));
            target->DrawRoundedRectangle(shape, solid, width);
        }
        return;
    }
    HBRUSH solid = CreateSolidBrush(color);
    HPEN pen = CreatePen(PS_SOLID, width > 0 ? static_cast<int>(width) : 1, width > 0 ? stroke : color);
    HGDIOBJ oldBrush = SelectObject(dc, solid), oldPen = SelectObject(dc, pen);
    int diameter = static_cast<int>(radius * 2);
    RoundRect(dc, rect.left, rect.top, rect.right, rect.bottom, diameter, diameter);
    SelectObject(dc, oldBrush);
    SelectObject(dc, oldPen);
    DeleteObject(solid);
    DeleteObject(pen);
}

bool Painter::text(IDWriteTextLayout *layout, float x, float y, COLORREF color) {
    if (!target) return false;
    solid->SetColor(d2dColor(color));
    target->DrawTextLayout(D2D1::Point2F(x - bounds.left, y - bounds.top), layout, solid, D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT);
    return true;
}

IUnknown *Painter::brush(COLORREF color) {
    if (!target || effectCount == 16) return nullptr;
    ID2D1SolidColorBrush *made = nullptr;
    if (FAILED(target->CreateSolidColorBrush(d2dColor(color), &made))) return nullptr;
    effects[effectCount++] = made;
    return made;
}

void Painter::end() {
    if (solid) solid->Release();
    solid = nullptr;
    for (int index = 0; index < effectCount; ++index) effects[index]->Release();
    effectCount = 0;
    if (target && target->EndDraw() == static_cast<HRESULT>(D2DERR_RECREATE_TARGET)) {
        sharedTarget->Release();
        sharedTarget = nullptr;
    }
    target = nullptr;
}

void label(HDC dc, HFONT font, COLORREF color, const wchar_t *text, RECT rect, UINT format) {
    HGDIOBJ previous = SelectObject(dc, font);
    SetBkMode(dc, TRANSPARENT);
    SetTextColor(dc, color);
    DrawTextW(dc, text, -1, &rect, format | DT_NOPREFIX);
    SelectObject(dc, previous);
}

static int CALLBACK faceFound(const LOGFONTW *, const TEXTMETRICW *, DWORD, LPARAM found) {
    *reinterpret_cast<bool *>(found) = true;
    return 0;
}

const wchar_t *iconFace() {
    static int fluent = -1;
    if (fluent < 0) {
        LOGFONTW query{};
        query.lfCharSet = DEFAULT_CHARSET;
        wcscpy_s(query.lfFaceName, L"Segoe Fluent Icons");
        bool found = false;
        HDC screen = GetDC(nullptr);
        EnumFontFamiliesExW(screen, &query, faceFound, reinterpret_cast<LPARAM>(&found), 0);
        ReleaseDC(nullptr, screen);
        fluent = found ? 1 : 0;
    }
    return fluent ? L"Segoe Fluent Icons" : L"Segoe MDL2 Assets";
}

HFONT glyphs(HWND window, int pixels) {
    struct Cached {
        int height;
        HFONT font;
    };
    static Cached cache[8]{};
    int height = -scaled(window, pixels);
    for (Cached &entry : cache) {
        if (entry.font && entry.height == height) return entry.font;
    }
    for (Cached &entry : cache) {
        if (!entry.font) {
            entry = {height, CreateFontW(height, 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                                         CLIP_DEFAULT_PRECIS, ANTIALIASED_QUALITY, DEFAULT_PITCH, iconFace())};
            return entry.font;
        }
    }
    DeleteObject(cache[0].font);
    cache[0] = {height, CreateFontW(height, 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                                    CLIP_DEFAULT_PRECIS, ANTIALIASED_QUALITY, DEFAULT_PITCH, iconFace())};
    return cache[0].font;
}

bool showsFocus(HWND window) { return GetFocus() == window && !(SendMessageW(window, WM_QUERYUISTATE, 0, 0) & UISF_HIDEFOCUS); }

void pushButton(HWND button, HDC dc, COLORREF background, bool hot, bool pressed, bool focused, bool primary, HFONT font, bool destructive) {
    Colors palette = colors(background);
    COLORREF labelText = palette.text;
    if (destructive) {
        // AskPanel's destructive and destructiveDark
        COLORREF red = nt_chrome_is_dark() ? RGB(0xFF, 0x63, 0x69) : RGB(0xE5, 0x48, 0x4D);
        if (primary) {
            palette.accent = red;
            palette.accentText = RGB(0xFF, 0xFF, 0xFF);
        } else {
            labelText = red;
        }
    }
    RECT client;
    GetClientRect(button, &client);
    bool enabled = IsWindowEnabled(button);
    COLORREF fill = primary && enabled ? (pressed ? mix(palette.accent, background, 0.25) : hot ? mix(palette.accent, background, 0.12) : palette.accent)
                                       : (pressed ? palette.neutralPressed : hot && enabled ? palette.neutralHot : palette.neutral);
    int room = scaled(button, 3);  // around the body, for the keyboard focus ring
    RECT body = client;
    InflateRect(&body, -room, -room);
    float radius = static_cast<float>(scaled(button, 4));
    wchar_t text[128];
    windowText(button, text, 128);
    // a `#rrggbb` label is a color swatch's: the color shows as a chip before it
    bool swatch = text[0] == L'#' && lstrlenW(text) == 7;
    COLORREF chip = 0;
    if (swatch) {
        unsigned value = 0;
        for (int index = 1; index < 7; ++index) {
            wchar_t c = text[index];
            value = value * 16 + static_cast<unsigned>(c >= L'0' && c <= L'9' ? c - L'0' : (c | 0x20) - L'a' + 10);
        }
        chip = RGB((value >> 16) & 0xFF, (value >> 8) & 0xFF, value & 0xFF);
    }
    RECT chipRect{};
    {
        Painter painter(dc, client);
        painter.fill(client, background);
        if (focused) painter.round(client, radius + room, background, palette.text, static_cast<float>(scaled(button, 2)));
        painter.round(body, radius, fill, primary && enabled ? fill : palette.border, 1);
        if (swatch) {
            int size = scaled(button, 12);
            chipRect = {body.left + scaled(button, 10), (body.top + body.bottom - size) / 2, 0, 0};
            chipRect.right = chipRect.left + size;
            chipRect.bottom = chipRect.top + size;
            painter.round(chipRect, static_cast<float>(scaled(button, 2)), chip, palette.border, 1);
        }
    }
    RECT textRect = body;
    UINT format = DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS;
    if (swatch) textRect.left = chipRect.right;
    label(dc, font, !enabled ? palette.disabled : primary ? palette.accentText : labelText, text, textRect, format);
}

namespace {
// boxLabel draws a check box's or radio button's text right of its glyph, with the focus rectangle around it
void boxLabel(HWND box, HDC dc, const Colors &palette, bool enabled, HFONT font, const RECT &client, const RECT &glyph) {
    wchar_t text[256];
    windowText(box, text, 256);
    RECT textRect{glyph.right + scaled(box, 8), client.top, client.right, client.bottom};
    label(dc, font, enabled ? palette.text : palette.disabled, text, textRect, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS);
    if (showsFocus(box)) {
        RECT used = textRect;
        HGDIOBJ previous = SelectObject(dc, font);
        DrawTextW(dc, text, -1, &used, DT_LEFT | DT_SINGLELINE | DT_CALCRECT | DT_NOPREFIX);
        SelectObject(dc, previous);
        OffsetRect(&used, 0, (textRect.bottom - textRect.top - (used.bottom - used.top)) / 2);
        InflateRect(&used, 2, 1);
        DrawFocusRect(dc, &used);
    }
}
// a radio button is a check box with a round glyph: checked fills it with the accent around a dot
void selector(HWND box, HDC dc, COLORREF background, bool hot, HFONT font, bool round) {
    Colors palette = colors(background);
    RECT client;
    GetClientRect(box, &client);
    int size = scaled(box, 18);
    RECT glyph{client.left, (client.bottom - size) / 2, client.left + size, (client.bottom - size) / 2 + size};
    bool checked = SendMessageW(box, BM_GETCHECK, 0, 0) == BST_CHECKED;
    bool enabled = IsWindowEnabled(box);
    hot = enabled && (hot || (SendMessageW(box, BM_GETSTATE, 0, 0) & BST_PUSHED));
    float radius = static_cast<float>(round ? size / 2 : scaled(box, 4));
    {
        Painter painter(dc, client);
        painter.fill(client, background);
        if (checked) {
            COLORREF fill = !enabled ? palette.border : hot ? mix(palette.accent, background, 0.12) : palette.accent;
            painter.round(glyph, radius, fill, fill, 1);
            if (round) {
                RECT dot = glyph;
                InflateRect(&dot, -size * 3 / 10, -size * 3 / 10);
                float dotRadius = static_cast<float>((dot.right - dot.left) / 2);
                painter.round(dot, dotRadius, palette.accentText, palette.accentText, 1);
            }
        } else {
            painter.round(glyph, radius, hot ? mix(palette.field, palette.text, 0.06) : palette.field, enabled ? palette.dim : palette.border, 1);
        }
    }
    if (checked && !round) label(dc, glyphs(box, 12), palette.accentText, L"\xE73E", glyph, DT_CENTER | DT_VCENTER | DT_SINGLELINE);
    boxLabel(box, dc, palette, enabled, font, client, glyph);
}
}  // namespace

void checkBox(HWND box, HDC dc, COLORREF background, bool hot, HFONT font) { selector(box, dc, background, hot, font, false); }

void radio(HWND box, HDC dc, COLORREF background, bool hot, HFONT font) { selector(box, dc, background, hot, font, true); }

void comboBox(HWND combo, HDC dc, COLORREF background, bool hot, HFONT font) {
    Colors palette = colors(background);
    RECT client;
    GetClientRect(combo, &client);
    bool enabled = IsWindowEnabled(combo), focused = GetFocus() == combo;
    float radius = static_cast<float>(scaled(combo, 4));
    {
        Painter painter(dc, client);
        painter.fill(client, background);
        COLORREF fill = hot && enabled ? mix(palette.field, palette.text, 0.06) : palette.field;
        painter.round(client, radius, fill, focused ? palette.accent : palette.border, 1);
        if (focused) {
            RECT line = client;
            InflateRect(&line, -scaled(combo, 2), 0);
            line.top = line.bottom - scaled(combo, 2);
            painter.fill(line, palette.accent);
        }
    }
    int chevron = scaled(combo, 28);
    wchar_t text[256];
    windowText(combo, text, 256);
    RECT textRect{client.left + scaled(combo, 10), client.top, client.right - chevron, client.bottom};
    label(dc, font, enabled ? palette.text : palette.disabled, text, textRect, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS);
    RECT glyph{client.right - chevron, client.top, client.right - scaled(combo, 4), client.bottom};
    label(dc, glyphs(combo, 10), enabled ? palette.dim : palette.disabled, L"\xE70D", glyph, DT_CENTER | DT_VCENTER | DT_SINGLELINE);
}

void toggle(HWND box, HDC dc, COLORREF background, bool hot, HFONT font) {
    Colors palette = colors(background);
    RECT client;
    GetClientRect(box, &client);
    bool on = SendMessageW(box, BM_GETCHECK, 0, 0) == BST_CHECKED;
    bool enabled = IsWindowEnabled(box);
    hot = enabled && (hot || (SendMessageW(box, BM_GETSTATE, 0, 0) & BST_PUSHED));
    int width = scaled(box, 40), height = scaled(box, 20);
    RECT track{client.right - width, (client.bottom - height) / 2, client.right, (client.bottom - height) / 2 + height};
    int knob = scaled(box, hot ? 14 : 12), inset = (height - knob) / 2;
    RECT dot{0, track.top + inset, 0, track.top + inset + knob};
    dot.left = on ? track.right - inset - knob - scaled(box, 1) : track.left + inset + scaled(box, 1);
    dot.right = dot.left + knob;
    {
        Painter painter(dc, client);
        painter.fill(client, background);
        float radius = static_cast<float>(height) / 2;
        if (on) {
            COLORREF fill = !enabled ? palette.border : hot ? mix(palette.accent, background, 0.12) : palette.accent;
            painter.round(track, radius, fill, fill, 1);
            painter.round(dot, static_cast<float>(knob) / 2, palette.accentText, palette.accentText, 0);
        } else {
            COLORREF edge = enabled ? palette.dim : palette.border;
            painter.round(track, radius, hot ? mix(palette.field, palette.text, 0.06) : palette.field, edge, 1);
            painter.round(dot, static_cast<float>(knob) / 2, edge, edge, 0);
        }
    }
    wchar_t text[256];
    windowText(box, text, 256);
    RECT textRect{client.left, client.top, track.left - scaled(box, 8), client.bottom};
    label(dc, font, enabled ? palette.text : palette.disabled, text, textRect, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS);
    if (showsFocus(box)) {
        RECT used = textRect;
        HGDIOBJ previous = SelectObject(dc, font);
        DrawTextW(dc, text, -1, &used, DT_LEFT | DT_SINGLELINE | DT_CALCRECT | DT_NOPREFIX);
        SelectObject(dc, previous);
        if (used.right > textRect.right) used.right = textRect.right;
        OffsetRect(&used, 0, (textRect.bottom - textRect.top - (used.bottom - used.top)) / 2);
        InflateRect(&used, 2, 1);
        DrawFocusRect(dc, &used);
    }
}

void spinButtons(HWND spin, HDC dc, COLORREF background, int hot, int pressed) {
    Colors palette = colors(background);
    RECT client;
    GetClientRect(spin, &client);
    bool enabled = IsWindowEnabled(spin);
    int gap = scaled(spin, 4), half = (client.right - client.left - gap) / 2;
    RECT halves[2] = {{client.left, client.top, client.left + half, client.bottom}, {client.right - half, client.top, client.right, client.bottom}};
    float radius = static_cast<float>(scaled(spin, 4));
    {
        Painter painter(dc, client);
        painter.fill(client, background);
        for (int index = 0; index < 2; ++index) {
            COLORREF fill = !enabled ? palette.neutral : pressed == index ? palette.neutralPressed : hot == index ? palette.neutralHot : palette.neutral;
            painter.round(halves[index], radius, fill, palette.border, 1);
        }
    }
    const wchar_t *chevrons[2] = {L"\xE70D", L"\xE70E"};
    for (int index = 0; index < 2; ++index) {
        label(dc, glyphs(spin, 10), enabled ? palette.text : palette.disabled, chevrons[index], halves[index], DT_CENTER | DT_VCENTER | DT_SINGLELINE);
    }
}

void field(Painter &painter, HWND child, const RECT &frame, const Colors &colors) {
    float radius = static_cast<float>(scaled(child, 4));
    bool focused = GetFocus() == child;
    painter.round(frame, radius, colors.field, colors.border, 1);
    if (!focused) return;
    RECT line = frame;
    InflateRect(&line, -scaled(child, 2), 0);
    line.top = line.bottom - scaled(child, 2);
    painter.fill(line, colors.accent);
}

}  // namespace draw

// see NativeShim.cpp: the shim stays clear of the MSVC STL
#ifdef _YVALS_CORE_H_
#error "NativeShim must not include the MSVC STL"
#endif

extern "C" int32_t nt_fluent_icons() { return wcscmp(draw::iconFace(), L"Segoe Fluent Icons") == 0; }

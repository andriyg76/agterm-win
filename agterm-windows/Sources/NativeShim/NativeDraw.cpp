#include "NativeDraw.h"

#include <math.h>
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

void Painter::ring(const RECT &rect, float radius, COLORREF stroke, float width) {
    if (target) {
        solid->SetColor(d2dColor(stroke));
        target->DrawRoundedRectangle(D2D1::RoundedRect(local(rect, width / 2), radius, radius), solid, width);
        return;
    }
    HPEN pen = CreatePen(PS_SOLID, static_cast<int>(width > 1 ? width : 1), stroke);
    HGDIOBJ oldBrush = SelectObject(dc, GetStockObject(NULL_BRUSH)), oldPen = SelectObject(dc, pen);
    const int diameter = static_cast<int>(radius * 2);
    RoundRect(dc, rect.left, rect.top, rect.right, rect.bottom, diameter, diameter);
    SelectObject(dc, oldBrush);
    SelectObject(dc, oldPen);
    DeleteObject(pen);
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

namespace {

ID2D1StrokeStyle *roundStroke() {
    static ID2D1StrokeStyle *made = [] {
        ID2D1StrokeStyle *style = nullptr;
        if (factory()) {
            factory()->CreateStrokeStyle(D2D1::StrokeStyleProperties(D2D1_CAP_STYLE_ROUND, D2D1_CAP_STYLE_ROUND, D2D1_CAP_STYLE_ROUND,
                                                                     D2D1_LINE_JOIN_ROUND), nullptr, 0, &style);
        }
        return style;
    }();
    return made;
}

struct Pt {
    float x, y;
};

}  // namespace

// The shapes are drawn on a 16 unit square, as the mock-ups beside the Mac's symbols were (#720).
bool Painter::symbol(UINT32 code, const RECT &box, COLORREF color, COLORREF behind) {
    if (!target || !factory()) return false;
    const float width = static_cast<float>(box.right - box.left), height = static_cast<float>(box.bottom - box.top);
    const float side = width < height ? width : height, k = side / 16;
    const float left = box.left - bounds.left + (width - side) / 2, top = box.top - bounds.top + (height - side) / 2;
    const float line = k * 1.15f;
    auto at = [&](float x, float y) { return D2D1::Point2F(left + x * k, top + y * k); };
    auto paint = [&](COLORREF value) { solid->SetColor(d2dColor(value)); };
    auto rounded = [&](float x0, float y0, float x1, float y1, float r, bool filled) {
        const D2D1_ROUNDED_RECT shape = D2D1::RoundedRect(D2D1::RectF(left + x0 * k, top + y0 * k, left + x1 * k, top + y1 * k), r * k, r * k);
        if (filled) target->FillRoundedRectangle(shape, solid);
        else target->DrawRoundedRectangle(shape, solid, line);
    };
    // a filled shape is also stroked with round joins, which softens its corners as an SF Symbol's are
    auto shape = [&](const Pt *points, int count, bool closed, bool filled, float stroke) {
        ID2D1PathGeometry *path = nullptr;
        ID2D1GeometrySink *sink = nullptr;
        if (FAILED(factory()->CreatePathGeometry(&path))) return;
        if (SUCCEEDED(path->Open(&sink))) {
            sink->BeginFigure(at(points[0].x, points[0].y), filled ? D2D1_FIGURE_BEGIN_FILLED : D2D1_FIGURE_BEGIN_HOLLOW);
            for (int index = 1; index < count; ++index) sink->AddLine(at(points[index].x, points[index].y));
            sink->EndFigure(closed ? D2D1_FIGURE_END_CLOSED : D2D1_FIGURE_END_OPEN);
            sink->Close();
            sink->Release();
            if (filled) target->FillGeometry(path, solid);
            target->DrawGeometry(path, solid, stroke * k, roundStroke());
        }
        path->Release();
    };
    auto dot = [&](float x, float y, float r) { target->FillEllipse(D2D1::Ellipse(at(x, y), r * k, r * k), solid); };
    auto grid = [&] {
        // three units apart, so the squares stay apart at 100%
        rounded(1.8f, 1.8f, 6.5f, 6.5f, 1.4f, false);
        rounded(9.5f, 1.8f, 14.2f, 6.5f, 1.4f, false);
        rounded(1.8f, 9.5f, 6.5f, 14.2f, 1.4f, false);
        rounded(9.5f, 9.5f, 14.2f, 14.2f, 1.4f, false);
    };
    auto flag = [&](bool filled) {
        { const Pt p[] = {{3.2f, 15.2f}, {3.2f, 1.6f}}; shape(p, static_cast<int>(sizeof p / sizeof *p), false, false, 1.15f); }
        { const Pt p[] = {{3.2f, 2.0f}, {6.5f, 1.0f}, {9.5f, 2.6f}, {13.4f, 1.8f}, {13.4f, 9.4f}, {9.5f, 10.2f}, {6.5f, 8.6f}, {3.2f, 9.6f}}; shape(p, static_cast<int>(sizeof p / sizeof *p), filled, filled,
              1.15f); }
    };
    paint(color);
    switch (code) {
    case 0xE756:  // terminal
        rounded(1.5f, 2.5f, 14.5f, 13.5f, 2.6f, false);
        // a small prompt in the upper left and its cursor on the baseline, as the Mac's `terminal`
        { const Pt p[] = {{4.4f, 5.2f}, {6.2f, 6.9f}, {4.4f, 8.6f}}; shape(p, static_cast<int>(sizeof p / sizeof *p), false, false, 1.15f); }
        { const Pt p[] = {{7.4f, 8.6f}, {10.4f, 8.6f}}; shape(p, static_cast<int>(sizeof p / sizeof *p), false, false, 1.15f); }
        return true;
    case 0xF0E2:  // square.grid.2x2
        grid();
        return true;
    case 0xE90D:  // rectangle.split.2x1
        rounded(1.5f, 2.5f, 14.5f, 13.5f, 2.6f, false);
        { const Pt p[] = {{8.0f, 2.5f}, {8.0f, 13.5f}}; shape(p, static_cast<int>(sizeof p / sizeof *p), false, false, 1.15f); }
        return true;
    case 0xE90E:  // rectangle.split.1x2
        rounded(1.5f, 2.5f, 14.5f, 13.5f, 2.6f, false);
        { const Pt p[] = {{1.5f, 8.0f}, {14.5f, 8.0f}}; shape(p, static_cast<int>(sizeof p / sizeof *p), false, false, 1.15f); }
        return true;
    case 0xE8A1: {  // list.bullet.rectangle
        rounded(1.5f, 2.5f, 14.5f, 13.5f, 2.6f, false);
        const float rows[] = {5.6f, 8.0f, 10.4f};
        for (float y : rows) {
            dot(4.8f, y, 0.75f);
            { const Pt p[] = {{6.8f, y}, {11.8f, y}}; shape(p, static_cast<int>(sizeof p / sizeof *p), false, false, 1.15f); }
        }
        return true;
    }
    case 0xECCD:  // rectangle.stack.badge.plus
        rounded(3.5f, 5.2f, 14.5f, 14.0f, 2.2f, false);
        { const Pt p[] = {{5.0f, 3.2f}, {13.0f, 3.2f}}; shape(p, static_cast<int>(sizeof p / sizeof *p), false, false, 1.15f); }
        { const Pt p[] = {{6.6f, 1.3f}, {11.4f, 1.3f}}; shape(p, static_cast<int>(sizeof p / sizeof *p), false, false, 1.15f); }
        paint(behind);
        dot(4.4f, 12.0f, 4.7f);
        paint(color);
        dot(4.4f, 12.0f, 3.5f);
        paint(behind);
        { const Pt p[] = {{2.6f, 12.0f}, {6.2f, 12.0f}}; shape(p, static_cast<int>(sizeof p / sizeof *p), false, false, 1.3f); }
        { const Pt p[] = {{4.4f, 10.2f}, {4.4f, 13.8f}}; shape(p, static_cast<int>(sizeof p / sizeof *p), false, false, 1.3f); }
        return true;
    case 0xF164:  // plus.rectangle
        rounded(1.5f, 2.5f, 14.5f, 13.5f, 2.6f, false);
        { const Pt p[] = {{8.0f, 5.4f}, {8.0f, 10.6f}}; shape(p, static_cast<int>(sizeof p / sizeof *p), false, false, 1.15f); }
        { const Pt p[] = {{5.4f, 8.0f}, {10.6f, 8.0f}}; shape(p, static_cast<int>(sizeof p / sizeof *p), false, false, 1.15f); }
        return true;
    case 0xE7C1:  // flag
    case 0xEB4B:  // flag.fill
        flag(code == 0xEB4B);
        return true;
    case 0x03DF:  // bolt.fill, StatusGlyph's ϟ
        { const Pt p[] = {{9.8f, 0.6f}, {2.6f, 9.4f}, {7.4f, 9.4f}, {6.2f, 15.4f}, {13.4f, 6.6f}, {8.6f, 6.6f}}; shape(p, static_cast<int>(sizeof p / sizeof *p), true, true, 0.8f); }
        return true;
    case 0x2605: {  // star.fill
        Pt points[10];
        for (int index = 0; index < 10; ++index) {
            const float radius = index % 2 ? 3.2f : 7.4f, angle = index * 3.14159265f / 5;
            points[index] = {8 + radius * sinf(angle), 8.6f - radius * cosf(angle)};
        }
        shape(points, 10, true, true, 0.8f);
        return true;
    }
    case 0x25C6:  // diamond.fill
        { const Pt p[] = {{8.0f, 1.6f}, {14.4f, 8.0f}, {8.0f, 14.4f}, {1.6f, 8.0f}}; shape(p, static_cast<int>(sizeof p / sizeof *p), true, true, 1.4f); }
        return true;
    case 0x25CF:  // circle.fill
        dot(8.0f, 8.0f, 5.6f);
        return true;
    case 0x25A0:  // square.fill
        rounded(2.6f, 2.6f, 13.4f, 13.4f, 2.0f, true);
        return true;
    case 0x25B2:  // triangle.fill
        { const Pt p[] = {{8.0f, 2.2f}, {14.2f, 13.2f}, {1.8f, 13.2f}}; shape(p, static_cast<int>(sizeof p / sizeof *p), true, true, 1.2f); }
        return true;
    case 0x25BC:  // triangle.fill, upside down
        { const Pt p[] = {{1.8f, 2.8f}, {14.2f, 2.8f}, {8.0f, 13.8f}}; shape(p, static_cast<int>(sizeof p / sizeof *p), true, true, 1.2f); }
        return true;
    case 0x25B6:  // play.fill
        { const Pt p[] = {{3.6f, 2.0f}, {14.0f, 8.0f}, {3.6f, 14.0f}}; shape(p, static_cast<int>(sizeof p / sizeof *p), true, true, 1.2f); }
        return true;
    case 0x2B2C:  // capsule.fill
        rounded(1.2f, 4.4f, 14.8f, 11.6f, 3.6f, true);
        return true;
    case 0x2714:  // checkmark
        { const Pt p[] = {{2.8f, 8.6f}, {6.4f, 12.4f}, {13.4f, 3.8f}}; shape(p, static_cast<int>(sizeof p / sizeof *p), false, false, 2.0f); }
        return true;
    default:
        return false;
    }
}

// The cloud and its placements are the #763 mock-up's, on the same 16 unit square; strokes keep their width at any scale.
bool Painter::cloud(const RECT &box, COLORREF color, COLORREF behind, bool twin, bool filled, bool bold, bool slashed) {
    if (!target || !factory()) return false;
    const float width = static_cast<float>(box.right - box.left), height = static_cast<float>(box.bottom - box.top);
    const float side = width < height ? width : height, k = side / 16;
    const float left = box.left - bounds.left + (width - side) / 2, top = box.top - bounds.top + (height - side) / 2;
    const float line = (bold ? 1.7f : 1.1f) * k;
    // shape is the cloud moved by `dx`, `dy` and scaled by `scale`
    auto shape = [&](float dx, float dy, float scale) -> ID2D1PathGeometry * {
        ID2D1PathGeometry *path = nullptr;
        ID2D1GeometrySink *sink = nullptr;
        if (FAILED(factory()->CreatePathGeometry(&path))) return nullptr;
        auto at = [&](float x, float y) { return D2D1::Point2F(left + (dx + x * scale) * k, top + (dy + y * scale) * k); };
        auto arc = [&](float x, float y, float radius) {
            const float r = radius * scale * k;
            sink->AddArc(D2D1::ArcSegment(at(x, y), D2D1::SizeF(r, r), 0, D2D1_SWEEP_DIRECTION_COUNTER_CLOCKWISE, D2D1_ARC_SIZE_SMALL));
        };
        if (SUCCEEDED(path->Open(&sink))) {
            sink->BeginFigure(at(4.6f, 12.5f), D2D1_FIGURE_BEGIN_FILLED);
            sink->AddLine(at(11.9f, 12.5f));
            arc(12.1f, 6.7f, 2.9f);
            arc(4.6f, 7.6f, 4.0f);
            arc(4.6f, 12.5f, 2.5f);
            sink->EndFigure(D2D1_FIGURE_END_CLOSED);
            sink->Close();
            sink->Release();
        }
        return path;
    };
    // each cloud is filled first, so the front one hides the back one's edge where they overlap
    auto stroke = [&](ID2D1PathGeometry *path, bool halo) {
        if (!path) return;
        if (halo) {
            solid->SetColor(d2dColor(behind));
            target->DrawGeometry(path, solid, line + 1.4f * k, roundStroke());
        }
        solid->SetColor(d2dColor(filled ? color : behind));
        target->FillGeometry(path, solid);
        solid->SetColor(d2dColor(color));
        target->DrawGeometry(path, solid, line, roundStroke());
        path->Release();
    };
    if (twin) {
        stroke(shape(5.2f, -1.6f, 0.68f), false);
        stroke(shape(-1.2f, 1.6f, 0.92f), filled);
    } else {
        stroke(shape(0, 0, 1), false);
    }
    if (slashed) {
        const D2D1_POINT_2F from = D2D1::Point2F(left + 2.2f * k, top + 2.2f * k), to = D2D1::Point2F(left + 13.8f * k, top + 13.8f * k);
        solid->SetColor(d2dColor(behind));
        target->DrawLine(from, to, solid, 2.7f * k, roundStroke());
        solid->SetColor(d2dColor(color));
        target->DrawLine(from, to, solid, 1.1f * k, roundStroke());
    }
    return true;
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
    bool editable = (GetWindowLongW(combo, GWL_STYLE) & 0x3) == CBS_DROPDOWN;
    bool enabled = IsWindowEnabled(combo), focused = GetFocus() == combo || (editable && IsChild(combo, GetFocus()));
    float radius = static_cast<float>(scaled(combo, 4));
    {
        Painter painter(dc, client);
        painter.fill(client, background);
        // an edit fills most of an editable combo in the field color, which hover would leave as a ring
        COLORREF fill = hot && enabled && !editable ? mix(palette.field, palette.text, 0.06) : palette.field;
        painter.round(client, radius, fill, focused ? palette.accent : palette.border, 1);
        if (focused) {
            RECT line = client;
            InflateRect(&line, -scaled(combo, 2), 0);
            line.top = line.bottom - scaled(combo, 2);
            painter.fill(line, palette.accent);
        }
    }
    int chevron = scaled(combo, 28);
    RECT glyph{client.right - chevron, client.top, client.right - scaled(combo, 4), client.bottom};
    COMBOBOXINFO info{sizeof(info)};
    if (editable && GetComboBoxInfo(combo, &info)) {
        // the edit reaches the combo's own button, so the chevron sits in that button, clear of the text
        glyph = RECT{info.rcButton.left, client.top, info.rcButton.right, client.bottom};
    } else {
        wchar_t text[256];
        windowText(combo, text, 256);
        RECT textRect{client.left + scaled(combo, 10), client.top, client.right - chevron, client.bottom};
        label(dc, font, enabled ? palette.text : palette.disabled, text, textRect, DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS);
    }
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

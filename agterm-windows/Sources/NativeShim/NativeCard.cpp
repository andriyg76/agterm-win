#include "NativeShim.h"
#include "NativeChrome.h"

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <commctrl.h>
#include <d2d1.h>
#include <dwmapi.h>

// The card: a modal dialog drawn in the chrome palette like agwinterm's, built from real child windows so UIA names
// them and the integration tests drive them as before (docs/plans/20261202-windows-modern-ui.md).

namespace {

// the integration tests read MessageBox's text id, fill the prompt's field and press buttons with TDM_CLICK_BUTTON
constexpr int contentId = 0xFFFF;
constexpr int instructionId = 0xFFFE;
constexpr int verificationId = 0xFFFD;
constexpr int fieldId = 100;
constexpr UINT clickButton = WM_USER + 102;
constexpr UINT_PTR cardSubclass = 4;  // above the skin's (3)
constexpr int maxButtons = 8;

struct Spec {
    const wchar_t *caption = L"";
    const wchar_t *instruction = nullptr;
    const wchar_t *content = nullptr;
    const wchar_t *labels[maxButtons]{};
    int ids[maxButtons]{};
    int count = 0;
    int initial = 0;  // the default button
    int cancel = -1;  // what Esc and the close box pick; -1 has neither
    const wchar_t *verification = nullptr;
    bool verified = false;
    const wchar_t *field = nullptr;  // non-null: a one-line field below the content, starting with this text
    wchar_t *answer = nullptr;
    int capacity = 0;
    int picked = -1;
};

struct Card;

struct Control {
    Card *card = nullptr;
    bool hot = false;
    bool isDefault = false;
};

struct Card {
    Spec *spec = nullptr;
    HWND dialog = nullptr;
    UINT dpi = 96;
    HFONT body = nullptr, heading = nullptr, glyph = nullptr;
    COLORREF contentBg = 0, footerBg = 0, text = 0, dim = 0, fieldBg = 0, border = 0, accent = 0, accentText = 0;
    COLORREF neutral = 0, neutralHot = 0, neutralPressed = 0;
    HBRUSH contentBrush = nullptr, fieldBrush = nullptr;
    HWND instruction = nullptr, content = nullptr, verification = nullptr, field = nullptr;
    HWND buttons[maxButtons]{};
    Control states[maxButtons]{};
    Control checkState;
    RECT fieldFrame{};
    int footerTop = 0;
    ID2D1DCRenderTarget *target = nullptr;

    int scaled(int value) const { return MulDiv(value, static_cast<int>(dpi), 96); }
};

COLORREF mix(COLORREF a, COLORREF b, double t) {
    auto channel = [t](int x, int y) { return static_cast<int>(x + (y - x) * t + 0.5); };
    return RGB(channel(GetRValue(a), GetRValue(b)), channel(GetGValue(a), GetGValue(b)), channel(GetBValue(a), GetBValue(b)));
}

double luminance(COLORREF color) { return (0.299 * GetRValue(color) + 0.587 * GetGValue(color) + 0.114 * GetBValue(color)) / 255; }

void colors(Card &card) {
    bool dark = nt_chrome_is_dark();
    const COLORREF white = RGB(0xFF, 0xFF, 0xFF);
    card.contentBg = nt_chrome_pal_bg();
    card.footerBg = nt_chrome_title_bg();
    card.text = nt_chrome_pal_text();
    card.dim = nt_chrome_pal_dim();
    card.fieldBg = dark ? mix(card.contentBg, card.text, 0.07) : mix(card.contentBg, white, 0.7);
    card.border = mix(card.contentBg, card.text, dark ? 0.16 : 0.18);
    card.neutral = dark ? mix(card.footerBg, card.text, 0.10) : mix(card.footerBg, white, 0.7);
    card.neutralHot = dark ? mix(card.footerBg, card.text, 0.15) : mix(card.footerBg, card.text, 0.04);
    card.neutralPressed = dark ? mix(card.footerBg, card.text, 0.07) : mix(card.footerBg, card.text, 0.08);
    card.accent = nt_chrome_accent();
    card.accentText = luminance(card.accent) > 0.6 ? RGB(0, 0, 0) : white;
    if (card.contentBrush) DeleteObject(card.contentBrush);
    if (card.fieldBrush) DeleteObject(card.fieldBrush);
    card.contentBrush = CreateSolidBrush(card.contentBg);
    card.fieldBrush = CreateSolidBrush(card.fieldBg);
}

ID2D1Factory *factory() {
    static ID2D1Factory *made = [] {
        ID2D1Factory *created = nullptr;
        return SUCCEEDED(D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, &created)) ? created : nullptr;
    }();
    return made;
}

D2D1_COLOR_F d2dColor(COLORREF color) { return D2D1::ColorF(GetRValue(color) / 255.f, GetGValue(color) / 255.f, GetBValue(color) / 255.f); }

// Painter fills and rounds shapes through Direct2D for antialiased corners, GDI when Direct2D is missing; text is drawn
// with GDI after end(), since GDI must not draw between BeginDraw and EndDraw.
struct Painter {
    Card &card;
    HDC dc;
    RECT bounds;
    ID2D1DCRenderTarget *target = nullptr;
    ID2D1SolidColorBrush *brush = nullptr;

    Painter(Card &owner, HDC context, const RECT &area) : card(owner), dc(context), bounds(area) {
        if (!card.target && factory()) {
            auto properties = D2D1::RenderTargetProperties(D2D1_RENDER_TARGET_TYPE_DEFAULT,
                                                           D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_IGNORE), 96, 96);
            factory()->CreateDCRenderTarget(&properties, &card.target);
        }
        if (card.target && SUCCEEDED(card.target->BindDC(dc, &bounds)) &&
            SUCCEEDED(card.target->CreateSolidColorBrush(d2dColor(0), &brush))) {
            target = card.target;
            target->BeginDraw();
        }
    }
    Painter(const Painter &) = delete;
    Painter &operator=(const Painter &) = delete;
    ~Painter() { end(); }

    D2D1_RECT_F local(const RECT &rect, float inset) const {
        return D2D1::RectF(rect.left - bounds.left + inset, rect.top - bounds.top + inset, rect.right - bounds.left - inset,
                           rect.bottom - bounds.top - inset);
    }

    void fill(const RECT &rect, COLORREF color) {
        if (target) {
            brush->SetColor(d2dColor(color));
            target->FillRectangle(local(rect, 0), brush);
            return;
        }
        HBRUSH solid = CreateSolidBrush(color);
        FillRect(dc, &rect, solid);
        DeleteObject(solid);
    }

    // round fills `rect` with `color` and strokes it `width` pixels wide inside its edge
    void round(const RECT &rect, float radius, COLORREF color, COLORREF stroke, float width) {
        if (target) {
            D2D1_ROUNDED_RECT shape = D2D1::RoundedRect(local(rect, width / 2), radius, radius);
            brush->SetColor(d2dColor(color));
            target->FillRoundedRectangle(shape, brush);
            if (width > 0) {
                brush->SetColor(d2dColor(stroke));
                target->DrawRoundedRectangle(shape, brush, width);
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

    void end() {
        if (brush) brush->Release();
        brush = nullptr;
        if (target && target->EndDraw() == static_cast<HRESULT>(D2DERR_RECREATE_TARGET)) {
            card.target->Release();
            card.target = nullptr;
        }
        target = nullptr;
    }
};

bool showsFocus(HWND window) { return GetFocus() == window && !(SendMessageW(window, WM_QUERYUISTATE, 0, 0) & UISF_HIDEFOCUS); }

void drawLabel(HDC dc, HFONT font, COLORREF color, const wchar_t *text, RECT rect, UINT format) {
    HGDIOBJ previous = SelectObject(dc, font);
    SetBkMode(dc, TRANSPARENT);
    SetTextColor(dc, color);
    DrawTextW(dc, text, -1, &rect, format | DT_NOPREFIX);
    SelectObject(dc, previous);
}

void hover(HWND window, Control &state, UINT message) {
    if (message == WM_MOUSELEAVE) {
        state.hot = false;
        InvalidateRect(window, nullptr, FALSE);
    } else if (!state.hot) {
        state.hot = true;
        TRACKMOUSEEVENT track{sizeof(track), TME_LEAVE, window, HOVER_DEFAULT};
        TrackMouseEvent(&track);
        InvalidateRect(window, nullptr, FALSE);
    }
}

// The window leaves room around the button's body for the keyboard focus ring.
int ringRoom(const Card &card) { return card.scaled(3); }

void paintButton(Card &card, const DRAWITEMSTRUCT &item) {
    int index = 0;
    while (index < card.spec->count && card.buttons[index] != item.hwndItem) ++index;
    if (index == card.spec->count) return;
    const Control &state = card.states[index];
    bool pressed = item.itemState & ODS_SELECTED;
    bool focused = (item.itemState & ODS_FOCUS) && !(item.itemState & ODS_NOFOCUSRECT);
    COLORREF fill = state.isDefault ? (pressed ? mix(card.accent, card.footerBg, 0.25) : state.hot ? mix(card.accent, card.footerBg, 0.12) : card.accent)
                                    : (pressed ? card.neutralPressed : state.hot ? card.neutralHot : card.neutral);
    RECT body = item.rcItem;
    InflateRect(&body, -ringRoom(card), -ringRoom(card));
    float radius = static_cast<float>(card.scaled(4));
    {
        Painter painter(card, item.hDC, item.rcItem);
        painter.fill(item.rcItem, card.footerBg);
        if (focused) painter.round(item.rcItem, radius + ringRoom(card), card.footerBg, card.text, static_cast<float>(card.scaled(2)));
        painter.round(body, radius, fill, state.isDefault ? fill : card.border, 1);
    }
    wchar_t label[128];
    GetWindowTextW(item.hwndItem, label, 128);
    drawLabel(item.hDC, card.body, state.isDefault ? card.accentText : card.text, label, body,
              DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS);
}

void paintCheck(Card &card, HWND box, HDC dc) {
    RECT client;
    GetClientRect(box, &client);
    int size = card.scaled(20);
    RECT glyph{client.left, (client.bottom - size) / 2, client.left + size, (client.bottom - size) / 2 + size};
    bool checked = SendMessageW(box, BM_GETCHECK, 0, 0) == BST_CHECKED;
    bool hot = card.checkState.hot || (SendMessageW(box, BM_GETSTATE, 0, 0) & BST_PUSHED);
    float radius = static_cast<float>(card.scaled(4));
    {
        Painter painter(card, dc, client);
        painter.fill(client, card.contentBg);
        if (checked) {
            COLORREF fill = hot ? mix(card.accent, card.contentBg, 0.12) : card.accent;
            painter.round(glyph, radius, fill, fill, 1);
        } else {
            painter.round(glyph, radius, hot ? mix(card.fieldBg, card.text, 0.06) : card.fieldBg, card.dim, 1);
        }
    }
    if (checked) drawLabel(dc, card.glyph, card.accentText, L"\xE73E", glyph, DT_CENTER | DT_VCENTER | DT_SINGLELINE);
    wchar_t text[256];
    GetWindowTextW(box, text, 256);
    RECT label{glyph.right + card.scaled(8), client.top, client.right, client.bottom};
    drawLabel(dc, card.body, IsWindowEnabled(box) ? card.text : nt_chrome_pal_disabled(), text, label,
              DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS);
    if (showsFocus(box)) {
        RECT used = label;
        HGDIOBJ previous = SelectObject(dc, card.body);
        DrawTextW(dc, text, -1, &used, DT_LEFT | DT_SINGLELINE | DT_CALCRECT | DT_NOPREFIX);
        SelectObject(dc, previous);
        OffsetRect(&used, 0, (label.bottom - label.top - (used.bottom - used.top)) / 2);
        InflateRect(&used, 2, 1);
        DrawFocusRect(dc, &used);
    }
}

void paintBackground(Card &card, HDC dc) {
    RECT client;
    GetClientRect(card.dialog, &client);
    Painter painter(card, dc, client);
    RECT content = client, footer = client;
    content.bottom = footer.top = card.footerTop;
    painter.fill(content, card.contentBg);
    painter.fill(footer, card.footerBg);
    if (!card.field) return;
    float radius = static_cast<float>(card.scaled(4));
    painter.round(card.fieldFrame, radius, card.fieldBg, card.border, 1);
    if (GetFocus() == card.field) {
        RECT line = card.fieldFrame;
        InflateRect(&line, -card.scaled(2), 0);
        line.top = line.bottom - card.scaled(2);
        painter.fill(line, card.accent);
    }
}

// Buttons are owner drawn, which the dialog manager never makes default: answering its WM_GETDLGCODE and keeping
// BS_OWNERDRAW through its BM_SETSTYLE lets the default move with focus as on a native dialog.
LRESULT CALLBACK buttonProcedure(HWND button, UINT message, WPARAM wParam, LPARAM lParam, UINT_PTR, DWORD_PTR data) {
    auto *state = reinterpret_cast<Control *>(data);
    switch (message) {
    case WM_GETDLGCODE: return DLGC_BUTTON | (state->isDefault ? DLGC_DEFPUSHBUTTON : DLGC_UNDEFPUSHBUTTON);
    case BM_SETSTYLE: {
        state->isDefault = (wParam & BS_TYPEMASK) == BS_DEFPUSHBUTTON;
        LRESULT result = DefSubclassProc(button, message, (wParam & ~static_cast<WPARAM>(BS_TYPEMASK)) | BS_OWNERDRAW, lParam);
        InvalidateRect(button, nullptr, FALSE);
        return result;
    }
    case WM_MOUSEMOVE:
    case WM_MOUSELEAVE: hover(button, *state, message); break;
    case WM_ERASEBKGND: return 1;
    case WM_NCDESTROY: RemoveWindowSubclass(button, buttonProcedure, cardSubclass); break;
    }
    return DefSubclassProc(button, message, wParam, lParam);
}

LRESULT CALLBACK checkProcedure(HWND box, UINT message, WPARAM wParam, LPARAM lParam, UINT_PTR, DWORD_PTR data) {
    auto *state = reinterpret_cast<Control *>(data);
    switch (message) {
    case WM_ERASEBKGND: return 1;
    case WM_PAINT: {
        PAINTSTRUCT ps;
        HDC dc = BeginPaint(box, &ps);
        paintCheck(*state->card, box, dc);
        EndPaint(box, &ps);
        return 0;
    }
    case WM_PRINTCLIENT: paintCheck(*state->card, box, reinterpret_cast<HDC>(wParam)); return 0;
    case WM_MOUSEMOVE:
    case WM_MOUSELEAVE: hover(box, *state, message); break;
    case BM_SETCHECK:
    case BM_SETSTATE:
    case WM_ENABLE:
    case WM_SETFOCUS:
    case WM_KILLFOCUS:
    case WM_UPDATEUISTATE: {
        LRESULT result = DefSubclassProc(box, message, wParam, lParam);
        InvalidateRect(box, nullptr, FALSE);
        return result;
    }
    case WM_NCDESTROY: RemoveWindowSubclass(box, checkProcedure, cardSubclass); break;
    }
    return DefSubclassProc(box, message, wParam, lParam);
}

void releaseFonts(Card &card) {
    HFONT fonts[] = {card.body, card.heading, card.glyph};
    for (HFONT font : fonts) {
        if (font) DeleteObject(font);
    }
    card.body = card.heading = card.glyph = nullptr;
}

HFONT makeFont(int pixels, UINT dpi, int weight, const wchar_t *face) {
    return CreateFontW(-MulDiv(pixels, static_cast<int>(dpi), 96), 0, 0, 0, weight, FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                       CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, face);
}

int measure(HDC dc, HFONT font, HWND window, int width) {
    wchar_t text[4096];
    GetWindowTextW(window, text, 4096);
    RECT rect{0, 0, width, 0};
    HGDIOBJ previous = SelectObject(dc, font);
    DrawTextW(dc, text, -1, &rect, DT_CALCRECT | DT_WORDBREAK | DT_EDITCONTROL | DT_NOPREFIX);
    SelectObject(dc, previous);
    return rect.bottom;
}

int textWidth(HDC dc, HFONT font, HWND window) {
    wchar_t text[128];
    GetWindowTextW(window, text, 128);
    RECT rect{0, 0, 0, 0};
    HGDIOBJ previous = SelectObject(dc, font);
    DrawTextW(dc, text, -1, &rect, DT_CALCRECT | DT_SINGLELINE | DT_NOPREFIX);
    SelectObject(dc, previous);
    return rect.right;
}

// place sizes the card for its text at `dpi` and puts it at `suggested`'s corner, or centered on its owner.
void place(Card &card, const RECT *suggested) {
    card.dpi = GetDpiForWindow(card.dialog);
    releaseFonts(card);
    card.body = makeFont(14, card.dpi, FW_NORMAL, L"Segoe UI");
    card.heading = makeFont(20, card.dpi, FW_SEMIBOLD, L"Segoe UI");
    card.glyph = makeFont(12, card.dpi, FW_NORMAL, L"Segoe MDL2 Assets");
    if (card.instruction) SendMessageW(card.instruction, WM_SETFONT, reinterpret_cast<WPARAM>(card.heading), FALSE);
    HWND bodies[] = {card.content, card.field, card.verification};
    for (HWND child : bodies) {
        if (child) SendMessageW(child, WM_SETFONT, reinterpret_cast<WPARAM>(card.body), FALSE);
    }
    for (int index = 0; index < card.spec->count; ++index) SendMessageW(card.buttons[index], WM_SETFONT, reinterpret_cast<WPARAM>(card.body), FALSE);

    int margin = card.scaled(24), width = card.scaled(456), inner = width - 2 * margin;
    HDC dc = GetDC(card.dialog);
    int y = margin;
    auto stack = [&](HWND child, HFONT font, int gap) {
        if (!child) return;
        if (y > margin) y += gap;
        int height = measure(dc, font, child, inner);
        MoveWindow(child, margin, y, inner, height, FALSE);
        y += height;
    };
    stack(card.instruction, card.heading, 0);
    stack(card.content, card.body, card.scaled(12));
    if (card.field) {
        if (y > margin) y += card.scaled(12);
        card.fieldFrame = {margin, y, margin + inner, y + card.scaled(32)};
        TEXTMETRICW metrics;
        HGDIOBJ previous = SelectObject(dc, card.body);
        GetTextMetricsW(dc, &metrics);
        SelectObject(dc, previous);
        int pad = card.scaled(10), line = metrics.tmHeight;
        MoveWindow(card.field, margin + pad, y + (card.scaled(32) - line) / 2, inner - 2 * pad, line, FALSE);
        y += card.scaled(32);
    }
    if (card.verification) {
        if (y > margin) y += card.scaled(16);
        MoveWindow(card.verification, margin, y, inner, card.scaled(24), FALSE);
        y += card.scaled(24);
    }
    y += margin;
    card.footerTop = y;

    int count = card.spec->count, gap = card.scaled(8), room = ringRoom(card), height = card.scaled(32);
    int slots = count < 2 ? 2 : count;
    int equal = (inner - gap * (slots - 1)) / slots;
    bool fits = true;
    for (int index = 0; index < count; ++index) fits = fits && textWidth(dc, card.body, card.buttons[index]) + card.scaled(24) <= equal;
    ReleaseDC(card.dialog, dc);
    y += margin;
    if (fits) {
        int x = margin + inner - (count * equal + (count - 1) * gap);
        for (int index = 0; index < count; ++index, x += equal + gap) {
            MoveWindow(card.buttons[index], x - room, y - room, equal + 2 * room, height + 2 * room, FALSE);
        }
        y += height;
    } else {
        for (int index = 0; index < count; ++index, y += height + gap) {
            MoveWindow(card.buttons[index], margin - room, y - room, inner + 2 * room, height + 2 * room, FALSE);
        }
        y -= gap;
    }
    y += margin;

    DWORD style = static_cast<DWORD>(GetWindowLongW(card.dialog, GWL_STYLE)), exStyle = static_cast<DWORD>(GetWindowLongW(card.dialog, GWL_EXSTYLE));
    RECT frame{0, 0, width, y};
    AdjustWindowRectExForDpi(&frame, style, FALSE, exStyle, card.dpi);
    int frameWidth = frame.right - frame.left, frameHeight = frame.bottom - frame.top;
    int left, top;
    if (suggested) {
        left = suggested->left;
        top = suggested->top;
    } else {
        RECT around;
        HWND owner = GetWindow(card.dialog, GW_OWNER);
        MONITORINFO monitor{};
        monitor.cbSize = sizeof(monitor);
        GetMonitorInfoW(MonitorFromWindow(owner ? owner : card.dialog, MONITOR_DEFAULTTONEAREST), &monitor);
        if (!owner || IsIconic(owner) || !GetWindowRect(owner, &around)) around = monitor.rcWork;
        left = around.left + (around.right - around.left - frameWidth) / 2;
        top = around.top + (around.bottom - around.top - frameHeight) / 2;
        const RECT &work = monitor.rcWork;
        if (left + frameWidth > work.right) left = work.right - frameWidth;
        if (top + frameHeight > work.bottom) top = work.bottom - frameHeight;
        if (left < work.left) left = work.left;
        if (top < work.top) top = work.top;
    }
    SetWindowPos(card.dialog, nullptr, left, top, frameWidth, frameHeight, SWP_NOZORDER | SWP_NOACTIVATE);
    RedrawWindow(card.dialog, nullptr, nullptr, RDW_INVALIDATE | RDW_ERASE | RDW_ALLCHILDREN);
}

void frame(Card &card) {
    BOOL dark = nt_chrome_is_dark() ? TRUE : FALSE;
    DwmSetWindowAttribute(card.dialog, 20 /* DWMWA_USE_IMMERSIVE_DARK_MODE */, &dark, sizeof(dark));
    // Windows 11 only; Windows 10 keeps its frame
    COLORREF caption = card.contentBg, text = card.text, border = card.border;
    DwmSetWindowAttribute(card.dialog, 34 /* DWMWA_BORDER_COLOR */, &border, sizeof(border));
    DwmSetWindowAttribute(card.dialog, 35 /* DWMWA_CAPTION_COLOR */, &caption, sizeof(caption));
    DwmSetWindowAttribute(card.dialog, 36 /* DWMWA_TEXT_COLOR */, &text, sizeof(text));
}

HWND add(Card &card, const wchar_t *className, const wchar_t *text, DWORD style, int id) {
    return CreateWindowExW(0, className, text, WS_CHILD | WS_VISIBLE | style, 0, 0, 0, 0, card.dialog,
                           reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)), GetModuleHandleW(nullptr), nullptr);
}

void build(Card &card) {
    Spec &spec = *card.spec;
    SetWindowTextW(card.dialog, spec.caption);
    // place() lays the card out again at each DPI; the dialog manager's own rescaling would fight it
    using Behavior = BOOL(WINAPI *)(HWND, DIALOG_DPI_CHANGE_BEHAVIORS, DIALOG_DPI_CHANGE_BEHAVIORS);
    if (auto set = reinterpret_cast<Behavior>(GetProcAddress(GetModuleHandleW(L"user32.dll"), "SetDialogDpiChangeBehavior"))) {
        set(card.dialog, DDC_DISABLE_ALL, DDC_DISABLE_ALL);
    }
    colors(card);
    frame(card);
    DWORD textStyle = SS_LEFT | SS_NOPREFIX | SS_EDITCONTROL;
    if (spec.instruction && *spec.instruction) card.instruction = add(card, L"Static", spec.instruction, textStyle, instructionId);
    if (spec.content && *spec.content) card.content = add(card, L"Static", spec.content, textStyle, contentId);
    if (spec.field) {
        card.field = add(card, L"Edit", spec.field, WS_TABSTOP | ES_AUTOHSCROLL, fieldId);
        SendMessageW(card.field, EM_SETMARGINS, EC_LEFTMARGIN | EC_RIGHTMARGIN, 0);
        SendMessageW(card.field, EM_SETSEL, 0, -1);
    }
    if (spec.verification) {
        card.verification = add(card, L"Button", spec.verification, WS_TABSTOP | BS_AUTOCHECKBOX, verificationId);
        card.checkState.card = &card;
        SetWindowSubclass(card.verification, checkProcedure, cardSubclass, reinterpret_cast<DWORD_PTR>(&card.checkState));
    }
    for (int index = 0; index < spec.count; ++index) {
        card.buttons[index] = add(card, L"Button", spec.labels[index], WS_TABSTOP | BS_OWNERDRAW | (index == 0 ? WS_GROUP : 0), spec.ids[index]);
        card.states[index].card = &card;
        SetWindowSubclass(card.buttons[index], buttonProcedure, cardSubclass, reinterpret_cast<DWORD_PTR>(&card.states[index]));
    }
    place(card, nullptr);
    SendMessageW(card.dialog, DM_SETDEFID, static_cast<WPARAM>(spec.ids[spec.initial]), 0);
    SendMessageW(card.dialog, WM_NEXTDLGCTL, reinterpret_cast<WPARAM>(card.field ? card.field : card.buttons[spec.initial]), TRUE);
}

void finish(Card &card, int index) {
    Spec &spec = *card.spec;
    if (card.field && spec.ids[index] == IDOK) GetWindowTextW(card.field, spec.answer, spec.capacity);
    if (card.verification) spec.verified = SendMessageW(card.verification, BM_GETCHECK, 0, 0) == BST_CHECKED;
    spec.picked = index;
    EndDialog(card.dialog, 1);
}

int indexOf(const Spec &spec, int id) {
    for (int index = 0; index < spec.count; ++index) {
        if (spec.ids[index] == id) return index;
    }
    return -1;
}

INT_PTR answer(HWND dialog, LRESULT result) {
    SetWindowLongPtrW(dialog, DWLP_MSGRESULT, result);
    return TRUE;
}

INT_PTR CALLBACK cardProcedure(HWND dialog, UINT message, WPARAM wParam, LPARAM lParam) {
    auto *card = reinterpret_cast<Card *>(GetWindowLongPtrW(dialog, DWLP_USER));
    if (message == WM_INITDIALOG) {
        card = reinterpret_cast<Card *>(lParam);
        SetWindowLongPtrW(dialog, DWLP_USER, lParam);
        card->dialog = dialog;
        build(*card);
        return FALSE;
    }
    if (!card) return FALSE;
    switch (message) {
    case WM_ERASEBKGND:
        paintBackground(*card, reinterpret_cast<HDC>(wParam));
        return answer(dialog, 1);
    case WM_CTLCOLORSTATIC:
    case WM_CTLCOLOREDIT: {
        auto dc = reinterpret_cast<HDC>(wParam);
        bool field = reinterpret_cast<HWND>(lParam) == card->field;
        SetTextColor(dc, card->text);
        SetBkColor(dc, field ? card->fieldBg : card->contentBg);
        return reinterpret_cast<INT_PTR>(field ? card->fieldBrush : card->contentBrush);
    }
    case WM_DRAWITEM:
        paintButton(*card, *reinterpret_cast<const DRAWITEMSTRUCT *>(lParam));
        return TRUE;
    case WM_COMMAND: {
        int id = LOWORD(wParam), code = HIWORD(wParam);
        if (id == fieldId) {
            if (code == EN_SETFOCUS || code == EN_KILLFOCUS) InvalidateRect(dialog, &card->fieldFrame, TRUE);
            return TRUE;
        }
        if (code != BN_CLICKED) return FALSE;
        int index = indexOf(*card->spec, id);
        if (index < 0 && id == IDCANCEL) index = card->spec->cancel;
        if (index >= 0) finish(*card, index);
        return TRUE;
    }
    case clickButton: {
        int index = indexOf(*card->spec, static_cast<int>(wParam));
        if (index >= 0) finish(*card, index);
        return answer(dialog, 0);
    }
    case WM_DPICHANGED:
        place(*card, reinterpret_cast<const RECT *>(lParam));
        return TRUE;
    case WM_DESTROY:
        releaseFonts(*card);
        if (card->contentBrush) DeleteObject(card->contentBrush);
        if (card->fieldBrush) DeleteObject(card->fieldBrush);
        if (card->target) card->target->Release();
        card->contentBrush = card->fieldBrush = nullptr;
        card->target = nullptr;
        return FALSE;
    }
    return FALSE;
}

// show runs the card modally and returns the picked button's index, or -1 when no dialog could be made.
int show(void *owner, Spec &spec) {
    if (spec.count < 1) return -1;
    if (spec.initial < 0 || spec.initial >= spec.count) spec.initial = 0;
    // a DLGTEMPLATE with no controls, menu, class or title: build() makes and sizes everything
    alignas(4) WORD layout[12] = {};
    DWORD style = WS_POPUP | WS_CAPTION | WS_CLIPCHILDREN | DS_MODALFRAME | (spec.cancel >= 0 ? WS_SYSMENU : 0);
    layout[0] = LOWORD(style);
    layout[1] = HIWORD(style);
    Card card;
    card.spec = &spec;
    uintptr_t cookie = nt_skin_controls_begin();
    INT_PTR shown = DialogBoxIndirectParamW(GetModuleHandleW(nullptr), reinterpret_cast<LPCDLGTEMPLATEW>(layout), static_cast<HWND>(owner), cardProcedure,
                                            reinterpret_cast<LPARAM>(&card));
    nt_skin_controls_end(cookie);
    return shown == 1 ? spec.picked : -1;
}

const wchar_t *wide(const uint16_t *text) { return reinterpret_cast<const wchar_t *>(text); }

}  // namespace

extern "C" int32_t nt_message_box(void *owner, const uint16_t *text, const uint16_t *caption, uint32_t type) {
    Spec spec;
    spec.caption = wide(caption);
    spec.content = wide(text);
    auto button = [&spec](const wchar_t *label, int id) {
        spec.labels[spec.count] = label;
        spec.ids[spec.count++] = id;
    };
    switch (type & MB_TYPEMASK) {
    case MB_OKCANCEL:
        button(L"OK", IDOK), button(L"Cancel", IDCANCEL);
        spec.cancel = 1;
        break;
    case MB_YESNO:
        button(L"Yes", IDYES), button(L"No", IDNO);
        break;
    case MB_YESNOCANCEL:
        button(L"Yes", IDYES), button(L"No", IDNO), button(L"Cancel", IDCANCEL);
        spec.cancel = 2;
        break;
    default:
        button(L"OK", IDOK);
        spec.cancel = 0;
        break;
    }
    spec.initial = static_cast<int>((type & MB_DEFMASK) >> 8);
    int picked = show(owner, spec);
    if (picked < 0) return MessageBoxW(static_cast<HWND>(owner), spec.content, spec.caption, type);
    return spec.ids[picked];
}

extern "C" int32_t nt_ask_choice(void *owner, const uint16_t *caption, const uint16_t *instruction, const uint16_t *content,
                                 const uint16_t *const *buttons, int32_t count) {
    return nt_ask_choice_verified(owner, caption, instruction, content, buttons, count, nullptr, nullptr);
}

extern "C" int32_t nt_ask_choice_verified(void *owner, const uint16_t *caption, const uint16_t *instruction, const uint16_t *content,
                                          const uint16_t *const *buttons, int32_t count, const uint16_t *verification,
                                          int32_t *verified) {
    if (verified) *verified = 0;
    Spec spec;
    spec.caption = wide(caption);
    spec.instruction = wide(instruction);
    spec.content = wide(content);
    spec.count = count < maxButtons ? count : maxButtons;
    for (int index = 0; index < spec.count; ++index) {
        spec.labels[index] = wide(buttons[index]);
        spec.ids[index] = 100 + index;
    }
    spec.verification = wide(verification);
    int picked = show(owner, spec);
    if (picked >= 0) {
        if (verified) *verified = spec.verified ? 1 : 0;
        return picked;
    }
    // no card: Yes, No and Cancel stand for the first two or three buttons, named in the text, and nothing is remembered
    if (count < 2) return 0;
    wchar_t body[2048] = {};
    const wchar_t *parts[] = {spec.instruction, L"\n\n", spec.content, L"\n\nYes: ", spec.labels[0], L"\nNo: ", spec.labels[1],
                              count < 3 ? L"" : L"\nCancel: ", count < 3 ? L"" : spec.labels[2]};
    size_t length = 0;
    for (const wchar_t *part : parts) {
        while (part && *part && length + 1 < sizeof(body) / sizeof(body[0])) body[length++] = *part++;
    }
    switch (MessageBoxW(static_cast<HWND>(owner), body, spec.caption, (count < 3 ? MB_YESNO : MB_YESNOCANCEL) | MB_ICONQUESTION)) {
    case IDYES: return 0;
    case IDNO: return 1;
    default: return 2;
    }
}

extern "C" int32_t nt_prompt_text(void *owner, const uint16_t *caption, const uint16_t *label, const uint16_t *initial, uint16_t *text,
                                  int32_t capacity) {
    if (!text || capacity < 1) return 0;
    text[0] = 0;
    Spec spec;
    spec.caption = wide(caption);
    spec.content = wide(label);
    spec.field = initial ? wide(initial) : L"";
    spec.answer = reinterpret_cast<wchar_t *>(text);
    spec.capacity = capacity;
    spec.labels[0] = L"OK", spec.ids[0] = IDOK;
    spec.labels[1] = L"Cancel", spec.ids[1] = IDCANCEL;
    spec.count = 2;
    spec.cancel = 1;
    return show(owner, spec) == 0 ? 1 : 0;
}

// see NativeShim.cpp: the shim stays clear of the MSVC STL
#ifdef _YVALS_CORE_H_
#error "NativeShim must not include the MSVC STL"
#endif

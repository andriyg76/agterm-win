#include "NativeShim.h"
#include "NativeChrome.h"
#include "NativeDraw.h"
#include "NativeMica.h"

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <commctrl.h>
#include <dwmapi.h>
#include <shellapi.h>

// The card: a modal dialog drawn in the chrome palette like agwinterm's, built from real child windows so UIA names
// them and the integration tests drive them as before (docs/plans/20261202-windows-modern-ui.md).

namespace {

// the integration tests read MessageBox's text id, fill the prompt's field and press buttons with TDM_CLICK_BUTTON
constexpr int contentId = 0xFFFF;
constexpr int instructionId = 0xFFFE;
constexpr int verificationId = 0xFFFD;
// out of the buttons' range: nt_ask_dialog numbers them from 100
constexpr int fieldId = 0xFFFC;
constexpr int firstChoiceId = 0xFF00;
constexpr UINT clickButton = WM_USER + 102;
constexpr UINT_PTR cardSubclass = 4;  // above the skin's (3)
constexpr int maxButtons = 8;
constexpr int maxChoices = 8;

struct Spec {
    const wchar_t *caption = L"";
    const wchar_t *instruction = nullptr;
    const wchar_t *content = nullptr;
    const wchar_t *labels[maxButtons]{};
    int ids[maxButtons]{};
    int count = 0;
    int initial = 0;  // the default button; -1 has none, so Enter answers nothing until a button has focus
    int cancel = -1;  // what Esc and the close box pick; -1 has neither
    int destructive = -1;  // the button drawn red
    const wchar_t *verification = nullptr;
    bool verified = false;
    const wchar_t *field = nullptr;  // non-null: a one-line field below the content, starting with this text
    const wchar_t *choices[maxChoices]{};  // a radio list below the content
    int choiceCount = 0;
    int choice = -1;  // the checked radio item, in and out
    const wchar_t *targets[maxButtons]{};  // non-null: a link opening this URL or path, in a row under the text; it keeps the card open
    bool icon = false;  // the app icon beside the text
    const uint8_t *qr = nullptr;  // qrSize rows of qrSize modules, nonzero dark, drawn under the instruction
    int qrSize = 0;
    const wchar_t *qrText = nullptr;  // non-null: the field text the QR was made for; other text shows qrNotice in its place
    const wchar_t *qrNotice = nullptr;
    unsigned staleButtons = 0;  // bit per button index, disabled while the QR is stale
    int token = 0;  // nonzero: nt_ask_dialog_close(token) takes the card down
    wchar_t *answer = nullptr;
    int capacity = 0;
    int picked = -1;
};

struct Card;

struct Control {
    Card *card = nullptr;
    bool hot = false;
    bool isDefault = false;
    bool round = false;  // a radio item, else the check box
};

struct Card {
    Spec *spec = nullptr;
    HWND dialog = nullptr;
    UINT dpi = 96;
    HFONT body = nullptr, heading = nullptr;
    COLORREF contentBg = 0, footerBg = 0, text = 0, fieldBg = 0, border = 0;
    HBRUSH contentBrush = nullptr, fieldBrush = nullptr;
    HWND instruction = nullptr, content = nullptr, verification = nullptr, field = nullptr;
    HWND buttons[maxButtons]{};
    Control states[maxButtons]{};
    Control checkState;
    HWND radios[maxChoices]{};
    Control radioStates[maxChoices]{};
    RECT fieldFrame{};
    RECT iconFrame{};
    RECT qrFrame{};
    bool stale = false;
    int footerTop = 0;

    int scaled(int value) const { return MulDiv(value, static_cast<int>(dpi), 96); }
};

void colors(Card &card) {
    card.contentBg = nt_chrome_pal_bg();
    card.footerBg = nt_chrome_surface_bg();
    draw::Colors content = draw::colors(card.contentBg);
    card.text = content.text;
    card.fieldBg = content.field;
    card.border = content.border;
    if (card.contentBrush) DeleteObject(card.contentBrush);
    if (card.fieldBrush) DeleteObject(card.fieldBrush);
    card.contentBrush = CreateSolidBrush(card.contentBg);
    card.fieldBrush = CreateSolidBrush(card.fieldBg);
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

// The window leaves room around the button's body for the keyboard focus ring, as draw::pushButton does.
int ringRoom(const Card &card) { return card.scaled(3); }

void paintButton(Card &card, const DRAWITEMSTRUCT &item) {
    int index = 0;
    while (index < card.spec->count && card.buttons[index] != item.hwndItem) ++index;
    if (index == card.spec->count) return;
    const Control &state = card.states[index];
    bool focused = (item.itemState & ODS_FOCUS) && !(item.itemState & ODS_NOFOCUSRECT);
    COLORREF under = card.spec->targets[index] ? card.contentBg : card.footerBg;
    mica::Keyed keyed(item.hwndItem, item.hDC, item.rcItem, card.contentBg);
    draw::pushButton(item.hwndItem, keyed.dc(), under, state.hot, item.itemState & ODS_SELECTED, focused, state.isDefault, card.body,
                     index == card.spec->destructive);
}

void paintCheck(const Control &state, HWND box, HDC dc) {
    Card &card = *state.card;
    RECT client;
    GetClientRect(box, &client);
    mica::Keyed keyed(box, dc, client, card.contentBg);
    if (state.round) {
        draw::radio(box, keyed.dc(), card.contentBg, state.hot, card.body);
    } else {
        draw::checkBox(box, keyed.dc(), card.contentBg, state.hot, card.body);
    }
}

// The card's text: a static, painted through Keyed while the card has Mica behind it.
LRESULT CALLBACK textProcedure(HWND text, UINT message, WPARAM wParam, LPARAM lParam, UINT_PTR, DWORD_PTR data) {
    auto *card = reinterpret_cast<Card *>(data);
    if (message == WM_PAINT && mica::on(text)) {
        PAINTSTRUCT ps;
        HDC dc = BeginPaint(text, &ps);
        RECT client;
        GetClientRect(text, &client);
        {
            mica::Keyed keyed(text, dc, client, card->contentBg);
            DefSubclassProc(text, WM_PRINTCLIENT, reinterpret_cast<WPARAM>(keyed.dc()), PRF_CLIENT | PRF_ERASEBKGND);
        }
        EndPaint(text, &ps);
        return 0;
    }
    if (message == WM_NCDESTROY) RemoveWindowSubclass(text, textProcedure, cardSubclass);
    return DefSubclassProc(text, message, wParam, lParam);
}

void paintBackground(Card &card, HDC target) {
    RECT client;
    GetClientRect(card.dialog, &client);
    mica::Keyed keyed(card.dialog, target, client, card.contentBg);
    HDC dc = keyed.dc();
    draw::Painter painter(dc, client);
    RECT content = client, footer = client;
    content.bottom = footer.top = card.footerTop;
    painter.fill(content, card.contentBg);
    painter.fill(footer, card.footerBg);
    if (card.field) draw::field(painter, card.field, card.fieldFrame, draw::colors(card.contentBg));
    if (card.spec->qr && card.stale) {
        painter.fill(card.qrFrame, card.fieldBg);
    } else if (card.spec->qr) {
        // black on white whatever the palette, whole pixels a module, so a camera reads it
        const Spec &spec = *card.spec;
        int module = (card.qrFrame.right - card.qrFrame.left) / spec.qrSize;
        painter.fill(card.qrFrame, RGB(255, 255, 255));
        for (int row = 0; row < spec.qrSize; ++row) {
            for (int column = 0; column < spec.qrSize; ++column) {
                if (!spec.qr[row * spec.qrSize + column]) continue;
                RECT cell{card.qrFrame.left + column * module, card.qrFrame.top + row * module, 0, 0};
                cell.right = cell.left + module;
                cell.bottom = cell.top + module;
                painter.fill(cell, RGB(0, 0, 0));
            }
        }
    }
    painter.end();
    if (card.spec->qr && card.stale) {
        int inset = card.scaled(12);
        RECT text{card.qrFrame.left + inset, card.qrFrame.top, card.qrFrame.right - inset, card.qrFrame.bottom};
        HGDIOBJ previous = SelectObject(dc, card.body);
        RECT measured = text;
        UINT flags = DT_CENTER | DT_WORDBREAK | DT_NOPREFIX;
        DrawTextW(dc, card.spec->qrNotice, -1, &measured, flags | DT_CALCRECT);
        text.top += (text.bottom - text.top - (measured.bottom - measured.top)) / 2;
        SetBkMode(dc, TRANSPARENT);
        SetTextColor(dc, card.text);
        DrawTextW(dc, card.spec->qrNotice, -1, &text, flags);
        SelectObject(dc, previous);
    }
    int size = card.iconFrame.right - card.iconFrame.left;
    if (HICON icon = card.spec->icon ? nt_app_icon(size) : nullptr) {
        DrawIconEx(dc, card.iconFrame.left, card.iconFrame.top, icon, size, size, 0, nullptr, DI_NORMAL);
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
        paintCheck(*state, box, dc);
        EndPaint(box, &ps);
        return 0;
    }
    case WM_PRINTCLIENT: paintCheck(*state, box, reinterpret_cast<HDC>(wParam)); return 0;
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
    HFONT fonts[] = {card.body, card.heading};
    for (HFONT font : fonts) {
        if (font) DeleteObject(font);
    }
    card.body = card.heading = nullptr;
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

int labelWidth(HDC dc, HFONT font, HWND window) {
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
    if (card.instruction) SendMessageW(card.instruction, WM_SETFONT, reinterpret_cast<WPARAM>(card.heading), FALSE);
    HWND bodies[] = {card.content, card.field, card.verification};
    for (HWND child : bodies) {
        if (child) SendMessageW(child, WM_SETFONT, reinterpret_cast<WPARAM>(card.body), FALSE);
    }
    for (int index = 0; index < card.spec->choiceCount; ++index) SendMessageW(card.radios[index], WM_SETFONT, reinterpret_cast<WPARAM>(card.body), FALSE);
    for (int index = 0; index < card.spec->count; ++index) SendMessageW(card.buttons[index], WM_SETFONT, reinterpret_cast<WPARAM>(card.body), FALSE);

    int margin = card.scaled(24), width = card.scaled(456), inner = width - 2 * margin;
    int room = ringRoom(card), height = card.scaled(32), gap = card.scaled(8);
    HDC dc = GetDC(card.dialog);
    int y = margin;
    // with the icon the text starts beside it and the rest of the card keeps the full width
    int textLeft = margin, textWidth = inner;
    if (card.spec->icon) {
        int size = card.scaled(48);
        card.iconFrame = {margin, margin, margin + size, margin + size};
        textLeft += size + card.scaled(16);
        textWidth -= size + card.scaled(16);
    }
    auto stack = [&](HWND child, HFONT font, int space) {
        if (!child) return;
        if (y > margin) y += space;
        int tall = measure(dc, font, child, textWidth);
        MoveWindow(child, textLeft, y, textWidth, tall, FALSE);
        y += tall;
    };
    stack(card.instruction, card.heading, 0);
    if (card.spec->qr) {
        int size = card.spec->qrSize, module = card.scaled(4);
        if (module * size > inner) module = inner / size;
        if (module < 1) module = 1;
        int side = module * size, left = margin + (inner - side) / 2;
        if (y > margin) y += card.scaled(16);
        card.qrFrame = {left, y, left + side, y + side};
        y += side;
    }
    stack(card.content, card.body, card.scaled(12));
    if (card.spec->icon && y < card.iconFrame.bottom) y = card.iconFrame.bottom;
    // links: natural widths, left to right, wrapping at the card's edge
    int x = margin;
    bool links = false;
    for (int index = 0; index < card.spec->count; ++index) {
        if (!card.spec->targets[index]) continue;
        int linkWidth = labelWidth(dc, card.body, card.buttons[index]) + card.scaled(24);
        if (!links) {
            y += card.scaled(16);
        } else if (x + linkWidth > margin + inner) {
            x = margin;
            y += height + gap;
        }
        MoveWindow(card.buttons[index], x - room, y - room, linkWidth + 2 * room, height + 2 * room, FALSE);
        x += linkWidth + gap;
        links = true;
    }
    if (links) y += height;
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
    for (int index = 0; index < card.spec->choiceCount; ++index) {
        y += index == 0 ? (y > margin ? card.scaled(16) : 0) : card.scaled(4);
        MoveWindow(card.radios[index], margin, y, inner, card.scaled(24), FALSE);
        y += card.scaled(24);
    }
    if (card.verification) {
        if (y > margin) y += card.scaled(16);
        MoveWindow(card.verification, margin, y, inner, card.scaled(24), FALSE);
        y += card.scaled(24);
    }
    y += margin;
    card.footerTop = y;

    HWND footer[maxButtons]{};
    int count = 0;
    for (int index = 0; index < card.spec->count; ++index) {
        if (!card.spec->targets[index]) footer[count++] = card.buttons[index];
    }
    int slots = count < 2 ? 2 : count;
    int equal = (inner - gap * (slots - 1)) / slots;
    bool fits = true;
    for (int index = 0; index < count; ++index) fits = fits && labelWidth(dc, card.body, footer[index]) + card.scaled(24) <= equal;
    ReleaseDC(card.dialog, dc);
    y += margin;
    if (fits) {
        x = margin + inner - (count * equal + (count - 1) * gap);
        for (int index = 0; index < count; ++index, x += equal + gap) {
            MoveWindow(footer[index], x - room, y - room, equal + 2 * room, height + 2 * room, FALSE);
        }
        y += height;
    } else {
        for (int index = 0; index < count; ++index, y += height + gap) {
            MoveWindow(footer[index], margin - room, y - room, inner + 2 * room, height + 2 * room, FALSE);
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

// restale compares the field with the text the QR was made for, then hides the QR and disables the buttons it names, or
// gives them back
void restale(Card &card) {
    const Spec &spec = *card.spec;
    if (!card.field || !spec.qr || !spec.qrText) return;
    wchar_t text[1024];
    GetWindowTextW(card.field, text, 1024);
    bool stale = lstrcmpW(text, spec.qrText) != 0;
    if (stale == card.stale) return;
    card.stale = stale;
    for (int index = 0; index < spec.count; ++index) {
        if (spec.staleButtons & (1u << index)) EnableWindow(card.buttons[index], !stale);
    }
    InvalidateRect(card.dialog, &card.qrFrame, TRUE);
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
    // an edit draws its text outside WM_PAINT, with no alpha, which would let Mica through it: a card with a field stays solid
    if (!spec.field) mica::enable(card.dialog, MARGINS{-1, -1, -1, -1});
    DWORD textStyle = SS_LEFT | SS_NOPREFIX | SS_EDITCONTROL;
    if (spec.instruction && *spec.instruction) card.instruction = add(card, L"Static", spec.instruction, textStyle, instructionId);
    if (spec.content && *spec.content) card.content = add(card, L"Static", spec.content, textStyle, contentId);
    HWND texts[] = {card.instruction, card.content};
    for (HWND text : texts) {
        if (text) SetWindowSubclass(text, textProcedure, cardSubclass, reinterpret_cast<DWORD_PTR>(&card));
    }
    if (spec.field) {
        card.field = add(card, L"Edit", spec.field, WS_TABSTOP | ES_AUTOHSCROLL, fieldId);
        SendMessageW(card.field, EM_SETMARGINS, EC_LEFTMARGIN | EC_RIGHTMARGIN, 0);
        SendMessageW(card.field, EM_SETSEL, 0, -1);
    }
    for (int index = 0; index < spec.choiceCount; ++index) {
        card.radios[index] = add(card, L"Button", spec.choices[index], BS_AUTORADIOBUTTON | (index == 0 ? WS_GROUP | WS_TABSTOP : 0),
                                 firstChoiceId + index);
        card.radioStates[index].card = &card;
        card.radioStates[index].round = true;
        SetWindowSubclass(card.radios[index], checkProcedure, cardSubclass, reinterpret_cast<DWORD_PTR>(&card.radioStates[index]));
        if (index == spec.choice) SendMessageW(card.radios[index], BM_SETCHECK, BST_CHECKED, 0);
    }
    if (spec.verification) {
        card.verification = add(card, L"Button", spec.verification, WS_TABSTOP | BS_AUTOCHECKBOX | WS_GROUP, verificationId);
        card.checkState.card = &card;
        SetWindowSubclass(card.verification, checkProcedure, cardSubclass, reinterpret_cast<DWORD_PTR>(&card.checkState));
    }
    for (int index = 0; index < spec.count; ++index) {
        card.buttons[index] = add(card, L"Button", spec.labels[index], WS_TABSTOP | BS_OWNERDRAW | (index == 0 ? WS_GROUP : 0), spec.ids[index]);
        card.states[index].card = &card;
        SetWindowSubclass(card.buttons[index], buttonProcedure, cardSubclass, reinterpret_cast<DWORD_PTR>(&card.states[index]));
    }
    place(card, nullptr);
    restale(card);
    HWND first = card.field;
    if (spec.initial >= 0) {
        SendMessageW(card.dialog, DM_SETDEFID, static_cast<WPARAM>(spec.ids[spec.initial]), 0);
        if (!first) first = card.buttons[spec.initial];
    } else if (!first) {
        // no default: focus starts in the radio list, or on no button at all, so Enter picks nothing
        first = spec.choice >= 0 ? card.radios[spec.choice] : nullptr;
    }
    if (first) SendMessageW(card.dialog, WM_NEXTDLGCTL, reinterpret_cast<WPARAM>(first), TRUE);
}

void finish(Card &card, int index) {
    Spec &spec = *card.spec;
    if (spec.targets[index]) {
        ShellExecuteW(card.dialog, L"open", spec.targets[index], nullptr, nullptr, SW_SHOWNORMAL);
        return;
    }
    if (card.field && index != spec.cancel) GetWindowTextW(card.field, spec.answer, spec.capacity);
    if (card.verification) spec.verified = SendMessageW(card.verification, BM_GETCHECK, 0, 0) == BST_CHECKED;
    for (int choice = 0; choice < spec.choiceCount; ++choice) {
        if (SendMessageW(card.radios[choice], BM_GETCHECK, 0, 0) == BST_CHECKED) spec.choice = choice;
    }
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
            if (code == EN_CHANGE) restale(*card);
            return TRUE;
        }
        if (code != BN_CLICKED || (id >= firstChoiceId && id < firstChoiceId + maxChoices)) return FALSE;
        int index = indexOf(*card->spec, id);
        if (index < 0 && id == IDCANCEL) index = card->spec->cancel;
        if (index >= 0 && IsWindowEnabled(card->buttons[index])) finish(*card, index);
        return TRUE;
    }
    case clickButton: {
        int index = indexOf(*card->spec, static_cast<int>(wParam));
        if (index >= 0 && IsWindowEnabled(card->buttons[index])) finish(*card, index);
        return answer(dialog, 0);
    }
    case WM_DPICHANGED:
        place(*card, reinterpret_cast<const RECT *>(lParam));
        return TRUE;
    case WM_DESTROY:
        releaseFonts(*card);
        if (card->contentBrush) DeleteObject(card->contentBrush);
        if (card->fieldBrush) DeleteObject(card->fieldBrush);
        card->contentBrush = card->fieldBrush = nullptr;
        return FALSE;
    }
    return FALSE;
}

// openCards lists the cards on screen, innermost last, for nt_ask_dialog_close
Card *openCards[16]{};
int openCount = 0;

// show runs the card modally and returns the picked button's index, -2 for one nt_ask_dialog_close took down, or -1 when
// no dialog could be made.
int show(void *owner, Spec &spec) {
    if (spec.count < 1) return -1;
    if (spec.initial >= spec.count) spec.initial = 0;
    // a DLGTEMPLATE with no controls, menu, class or title: build() makes and sizes everything
    alignas(4) WORD layout[12] = {};
    DWORD style = WS_POPUP | WS_CAPTION | WS_CLIPCHILDREN | DS_MODALFRAME | (spec.cancel >= 0 ? WS_SYSMENU : 0);
    layout[0] = LOWORD(style);
    layout[1] = HIWORD(style);
    Card card;
    card.spec = &spec;
    uintptr_t cookie = nt_skin_controls_begin();
    bool listed = openCount < 16;
    if (listed) openCards[openCount++] = &card;
    INT_PTR shown = DialogBoxIndirectParamW(GetModuleHandleW(nullptr), reinterpret_cast<LPCDLGTEMPLATEW>(layout), static_cast<HWND>(owner), cardProcedure,
                                            reinterpret_cast<LPARAM>(&card));
    if (listed) {
        for (int index = 0; index < openCount; ++index) {
            if (openCards[index] != &card) continue;
            for (int rest = index; rest + 1 < openCount; ++rest) openCards[rest] = openCards[rest + 1];
            --openCount;
            break;
        }
    }
    nt_skin_controls_end(cookie);
    if (shown == 2) return -2;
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

extern "C" int32_t nt_ask_dialog(void *owner, const uint16_t *caption, const uint16_t *instruction, const uint16_t *content,
                                 const uint16_t *const *buttons, const int32_t *ids, int32_t count, int32_t initial, int32_t cancel,
                                 int32_t destructive, const uint16_t *verification, int32_t *verified, const uint16_t *field, uint16_t *text, int32_t capacity,
                                 const uint16_t *const *choices, int32_t choiceCount, int32_t *choice, const uint8_t *qr, int32_t qrSize,
                                 const uint16_t *qrText, const uint16_t *qrNotice, uint32_t staleButtons, int32_t token) {
    if (verified) *verified = 0;
    if (text && capacity > 0) text[0] = 0;
    Spec spec;
    spec.caption = wide(caption);
    spec.instruction = wide(instruction);
    spec.content = wide(content);
    spec.count = count < maxButtons ? count : maxButtons;
    for (int index = 0; index < spec.count; ++index) {
        spec.labels[index] = wide(buttons[index]);
        spec.ids[index] = ids ? ids[index] : 100 + index;
    }
    spec.initial = initial;
    spec.cancel = cancel < spec.count ? cancel : -1;
    spec.destructive = destructive;
    spec.verification = wide(verification);
    spec.choiceCount = choices && choiceCount > 0 ? (choiceCount < maxChoices ? choiceCount : maxChoices) : 0;
    for (int index = 0; index < spec.choiceCount; ++index) spec.choices[index] = wide(choices[index]);
    spec.choice = choice && *choice < spec.choiceCount ? *choice : -1;
    if (qr && qrSize > 0) {
        spec.qr = qr;
        spec.qrSize = qrSize;
        spec.qrText = wide(qrText);
        spec.qrNotice = qrNotice ? wide(qrNotice) : L"";
        spec.staleButtons = staleButtons;
    }
    spec.token = token;
    if (field && text && capacity > 0) {
        spec.field = wide(field);
        spec.answer = reinterpret_cast<wchar_t *>(text);
        spec.capacity = capacity;
    }
    int picked = show(owner, spec);
    if (picked == -2) return -2;
    if (picked >= 0) {
        if (verified) *verified = spec.verified ? 1 : 0;
        if (choice) *choice = spec.choice;
        return picked;
    }
    // no card: a plain message box, its OK standing for the default button and Cancel for the cancel button
    wchar_t body[2048] = {};
    const wchar_t *parts[] = {spec.instruction, L"\n\n", spec.content};
    size_t length = 0;
    for (const wchar_t *part : parts) {
        while (part && *part && length + 1 < sizeof(body) / sizeof(body[0])) body[length++] = *part++;
    }
    int answer = MessageBoxW(static_cast<HWND>(owner), body, spec.caption, (spec.cancel >= 0 ? MB_OKCANCEL : MB_OK) | MB_ICONQUESTION);
    if (answer == IDCANCEL) return spec.cancel;
    if (spec.answer) lstrcpynW(spec.answer, spec.field, spec.capacity);
    return spec.initial >= 0 && spec.initial < spec.count ? spec.initial : 0;
}

extern "C" int32_t nt_about_card(void *owner, const uint16_t *caption, const uint16_t *title, const uint16_t *details,
                                 const uint16_t *const *links, const uint16_t *const *targets, int32_t count, const uint16_t *action,
                                 const uint16_t *close) {
    Spec spec;
    spec.caption = wide(caption);
    spec.instruction = wide(title);
    spec.content = wide(details);
    spec.icon = true;
    for (int index = 0; index < count && spec.count < maxButtons - 2; ++index) {
        spec.labels[spec.count] = wide(links[index]);
        spec.targets[spec.count] = wide(targets[index]);
        spec.ids[spec.count++] = 200 + index;
    }
    int actionIndex = -1;
    if (action) {
        actionIndex = spec.count;
        spec.labels[spec.count] = wide(action);
        spec.ids[spec.count++] = 100;
    }
    spec.labels[spec.count] = wide(close);
    spec.ids[spec.count] = IDOK;
    spec.initial = spec.cancel = spec.count++;
    int picked = show(owner, spec);
    if (picked >= 0) return picked == actionIndex ? 1 : 0;
    wchar_t body[2048] = {};
    const wchar_t *parts[] = {spec.instruction, L"\n", spec.content};
    size_t length = 0;
    for (const wchar_t *part : parts) {
        while (part && *part && length + 1 < sizeof(body) / sizeof(body[0])) body[length++] = *part++;
    }
    MessageBoxW(static_cast<HWND>(owner), body, spec.caption, MB_OK | MB_ICONINFORMATION);
    return 0;
}

// see NativeShim.cpp: the shim stays clear of the MSVC STL
#ifdef _YVALS_CORE_H_
#error "NativeShim must not include the MSVC STL"
#endif

extern "C" void nt_ask_dialog_close(int32_t token) {
    if (token == 0) return;
    for (int index = 0; index < openCount; ++index) {
        Card *card = openCards[index];
        if (card->spec->token == token && card->dialog) {
            EndDialog(card->dialog, 2);
            return;
        }
    }
}

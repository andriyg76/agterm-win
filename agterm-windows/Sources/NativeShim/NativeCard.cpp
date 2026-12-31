#include "NativeShim.h"
#include "NativeStrings.h"
#include "NativeChrome.h"
#include "NativeDraw.h"
#include "NativeMica.h"

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <commctrl.h>
#include <dwmapi.h>
#include <shellapi.h>
#include <uxtheme.h>

// The card: a modal dialog drawn in the chrome palette like agwinterm's, built from real child windows so UIA names
// them and the integration tests drive them as before (docs/plans/20261202-windows-modern-ui.md).

namespace {

const wchar_t *wide16(const uint16_t *text) { return text ? reinterpret_cast<const wchar_t *>(text) : L""; }

// the integration tests read MessageBox's text id, fill the prompt's field and press buttons with TDM_CLICK_BUTTON
constexpr int contentId = 0xFFFF;
constexpr int instructionId = 0xFFFE;
constexpr int verificationId = 0xFFFD;
// out of the buttons' range: nt_ask_dialog numbers them from 100
constexpr int fieldId = 0xFFFC;

// secretMode makes the next card's field a masked one whose text is sealed, never copied out (#588); see
// nt_ask_dialog_secret. The cards are modal on the main thread, so one pending request is all there is.
struct SecretMode {
    bool on = false;
    void **sealed = nullptr;
    uint32_t *bytes = nullptr;
    uint32_t *capacity = nullptr;
    const uint16_t *name = nullptr;
    const uint16_t *footnote = nullptr;
    const uint16_t *alert = nullptr;
};
SecretMode secretMode;
constexpr int firstChoiceId = 0xFF00;
constexpr UINT clickButton = WM_USER + 102;
constexpr UINT_PTR cardSubclass = 4;  // above the skin's (3)
constexpr int maxButtons = 8;
constexpr int maxChoices = 8;
// a form row's controls are numbered firstRowId + row * rowIds + their index, below the choices' range
constexpr int firstRowId = 0xF000;
constexpr int rowIds = 8;
constexpr int maxRows = 32;
constexpr int maxSegments = 4;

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
    nt_dialog_row *rows = nullptr;  // form rows under the content, their values kept current as they change
    int rowCount = 0;
    nt_dialog_row_changed changed = nullptr;
    void *context = nullptr;
    bool aside = false;  // at the right of the owner, so what the rows change stays in sight
    const wchar_t *footnote = nullptr;  // dim text at the footer's left
    const wchar_t *alert = nullptr;  // a red line under the content
    int focusRow = -1;  // the row whose control starts with the keyboard; -1: the usual first control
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
    bool segment = false;  // a push-like radio item of a segments row
};

struct RowControls {
    HWND label = nullptr, detail = nullptr, combo = nullptr, check = nullptr;
    HWND segments[maxSegments]{};
    Control segmentStates[maxSegments];
    Control checkState;
};

struct Card {
    Spec *spec = nullptr;
    HWND dialog = nullptr;
    UINT dpi = 96;
    HFONT body = nullptr, heading = nullptr;
    COLORREF contentBg = 0, footerBg = 0, text = 0, fieldBg = 0, border = 0;
    HBRUSH contentBrush = nullptr, fieldBrush = nullptr;
    HWND instruction = nullptr, content = nullptr, verification = nullptr, field = nullptr;
    bool secret = false;  // the field is masked and its text sealed (#588)
    HWND buttons[maxButtons]{};
    Control states[maxButtons]{};
    Control checkState;
    HWND radios[maxChoices]{};
    Control radioStates[maxChoices]{};
    RowControls rows[maxRows];
    HWND rowsHost = nullptr;  // holds the rows' controls and scrolls them when the card would outgrow the screen
    int rowsScroll = 0, rowsContent = 0, rowsView = 0;
    HWND tips = nullptr;  // names a row's label or detail the card cuts short
    HWND footnote = nullptr;
    HWND alert = nullptr;
    HBRUSH footerBrush = nullptr;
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
    if (card.footerBrush) DeleteObject(card.footerBrush);
    card.contentBrush = CreateSolidBrush(card.contentBg);
    card.fieldBrush = CreateSolidBrush(card.fieldBg);
    card.footerBrush = CreateSolidBrush(card.footerBg);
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

// paintSegment draws a segments row's item: accent-filled while chosen, as a Fluent segmented control.
void paintSegment(const Control &state, HWND box, HDC dc) {
    Card &card = *state.card;
    RECT client;
    GetClientRect(box, &client);
    draw::Colors palette = draw::colors(card.contentBg);
    bool on = SendMessageW(box, BM_GETCHECK, 0, 0) == BST_CHECKED, enabled = IsWindowEnabled(box) != FALSE;
    COLORREF fill = on ? palette.accent : state.hot && enabled ? palette.neutralHot : palette.field;
    draw::Painter painter(dc, client);
    painter.fill(client, card.contentBg);
    painter.round(client, static_cast<float>(card.scaled(4)), fill, on ? palette.accent : palette.border, 1.0f);
    if (GetFocus() == box && draw::showsFocus(box)) {
        RECT ring = client;
        InflateRect(&ring, -card.scaled(2), -card.scaled(2));
        painter.ring(ring, static_cast<float>(card.scaled(3)), on ? palette.accentText : palette.text, static_cast<float>(card.scaled(1)) + 0.5f);
    }
    painter.end();
    wchar_t text[128];
    GetWindowTextW(box, text, 128);
    draw::label(dc, card.body, on ? palette.accentText : enabled ? palette.text : palette.disabled, text, client,
                DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX | DT_END_ELLIPSIS);
}

void paintCheck(const Control &state, HWND box, HDC dc) {
    Card &card = *state.card;
    if (state.segment) {
        paintSegment(state, box, dc);
        return;
    }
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

void showFocused(Card &card, HWND control);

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
        if (message == WM_SETFOCUS) showFocused(*state->card, box);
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

// tipCutRows gives each check row whose name or detail the card cuts short a tooltip with the whole text.
void tipCutRows(Card &card, HDC dc, int checkColumn, int detailWidth) {
    if (!card.tips) {
        card.tips = CreateWindowExW(WS_EX_TOPMOST, TOOLTIPS_CLASSW, nullptr, WS_POPUP | TTS_NOPREFIX | TTS_ALWAYSTIP, 0, 0, 0, 0, card.dialog,
                                    nullptr, GetModuleHandleW(nullptr), nullptr);
        SetWindowTheme(card.tips, nt_chrome_is_dark() ? L"DarkMode_Explorer" : nullptr, nullptr);
    }
    for (int row = 0; row < card.spec->rowCount; ++row) {
        const nt_dialog_row &spec = card.spec->rows[row];
        if (spec.kind != 2) continue;
        struct Part { HWND window; const uint16_t *text; bool cut; };
        Part parts[] = {
            {card.rows[row].check, spec.label, labelWidth(dc, card.body, card.rows[row].check) + card.scaled(32) > checkColumn - card.scaled(8)},
            {card.rows[row].detail, spec.detail, card.rows[row].detail && labelWidth(dc, card.body, card.rows[row].detail) > detailWidth},
        };
        for (Part &part : parts) {
            if (!part.window) continue;
            TTTOOLINFOW tool{};
            tool.cbSize = sizeof(tool);
            tool.uFlags = TTF_IDISHWND | TTF_SUBCLASS;
            tool.hwnd = card.dialog;
            tool.uId = reinterpret_cast<UINT_PTR>(part.window);
            SendMessageW(card.tips, TTM_DELTOOLW, 0, reinterpret_cast<LPARAM>(&tool));
            if (!part.cut) continue;
            tool.lpszText = const_cast<wchar_t *>(wide16(part.text));
            SendMessageW(card.tips, TTM_ADDTOOLW, 0, reinterpret_cast<LPARAM>(&tool));
        }
    }
}

// scrollRows moves the rows to `position`, kept within the rows' room.
void scrollRows(Card &card, int position) {
    int most = card.rowsContent - card.rowsView;
    if (position > most) position = most;
    if (position < 0) position = 0;
    if (position == card.rowsScroll) return;
    int by = card.rowsScroll - position;
    card.rowsScroll = position;
    SetScrollPos(card.rowsHost, SB_VERT, position, TRUE);
    ScrollWindowEx(card.rowsHost, 0, by, nullptr, nullptr, nullptr, nullptr, SW_SCROLLCHILDREN | SW_INVALIDATE | SW_ERASE);
}

// showFocused scrolls a row control that takes the keyboard into view.
void showFocused(Card &card, HWND control) {
    if (!card.rowsHost || GetParent(control) != card.rowsHost) return;
    RECT rect;
    GetWindowRect(control, &rect);
    MapWindowPoints(nullptr, card.rowsHost, reinterpret_cast<POINT *>(&rect), 2);
    if (rect.top < 0) {
        scrollRows(card, card.rowsScroll + rect.top);
    } else if (rect.bottom > card.rowsView) {
        scrollRows(card, card.rowsScroll + rect.bottom - card.rowsView);
    }
}

LRESULT CALLBACK rowsProcedure(HWND host, UINT message, WPARAM wParam, LPARAM lParam) {
    auto *card = reinterpret_cast<Card *>(GetWindowLongPtrW(host, GWLP_USERDATA));
    switch (message) {
    case WM_NCCREATE:
        SetWindowLongPtrW(host, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(reinterpret_cast<CREATESTRUCTW *>(lParam)->lpCreateParams));
        break;
    // the rows' notifications and colors are the card's, as when the rows were its own children
    case WM_COMMAND:
    case WM_NOTIFY:
    case WM_DRAWITEM:
    case WM_CTLCOLORSTATIC:
    case WM_CTLCOLORBTN:
    case WM_CTLCOLOREDIT:
    case WM_CTLCOLORLISTBOX:
        return SendMessageW(GetParent(host), message, wParam, lParam);
    case WM_ERASEBKGND:
        if (!card) break;
        RECT client;
        GetClientRect(host, &client);
        FillRect(reinterpret_cast<HDC>(wParam), &client, card->contentBrush);
        return 1;
    case WM_VSCROLL: {
        if (!card) break;
        int line = card->scaled(32), position = card->rowsScroll;
        switch (LOWORD(wParam)) {
        case SB_LINEUP: position -= line; break;
        case SB_LINEDOWN: position += line; break;
        case SB_PAGEUP: position -= card->rowsView; break;
        case SB_PAGEDOWN: position += card->rowsView; break;
        case SB_TOP: position = 0; break;
        case SB_BOTTOM: position = card->rowsContent; break;
        case SB_THUMBTRACK:
        case SB_THUMBPOSITION: {
            SCROLLINFO scroll{};
            scroll.cbSize = sizeof(scroll);
            scroll.fMask = SIF_TRACKPOS;
            GetScrollInfo(host, SB_VERT, &scroll);
            position = scroll.nTrackPos;
            break;
        }
        default: break;
        }
        scrollRows(*card, position);
        return 0;
    }
    case WM_MOUSEWHEEL:
        if (!card) break;
        scrollRows(*card, card->rowsScroll - GET_WHEEL_DELTA_WPARAM(wParam) * card->scaled(32) * 3 / WHEEL_DELTA);
        return 0;
    default: break;
    }
    return DefWindowProcW(host, message, wParam, lParam);
}

HWND makeRowsHost(Card &card) {
    static ATOM registered = 0;
    if (!registered) {
        WNDCLASSEXW rowsClass{};
        rowsClass.cbSize = sizeof(rowsClass);
        rowsClass.lpfnWndProc = rowsProcedure;
        rowsClass.hInstance = GetModuleHandleW(nullptr);
        rowsClass.hCursor = LoadCursorW(nullptr, MAKEINTRESOURCEW(32512));  // IDC_ARROW, which is narrow without UNICODE
        rowsClass.lpszClassName = L"agterm-card-rows";
        registered = RegisterClassExW(&rowsClass);
    }
    HWND host = CreateWindowExW(WS_EX_CONTROLPARENT, L"agterm-card-rows", nullptr, WS_CHILD | WS_VISIBLE | WS_VSCROLL | WS_CLIPCHILDREN, 0, 0, 0,
                                0, card.dialog, nullptr, GetModuleHandleW(nullptr), &card);
    SetWindowTheme(host, nt_chrome_is_dark() ? L"DarkMode_Explorer" : nullptr, nullptr);
    return host;
}

// place sizes the card for its text at `dpi` and puts it at `suggested`'s corner, or centered on its owner.
void place(Card &card, const RECT *suggested) {
    card.dpi = GetDpiForWindow(card.dialog);
    releaseFonts(card);
    card.body = makeFont(14, card.dpi, FW_NORMAL, L"Segoe UI");
    card.heading = makeFont(20, card.dpi, FW_SEMIBOLD, L"Segoe UI");
    if (card.instruction) SendMessageW(card.instruction, WM_SETFONT, reinterpret_cast<WPARAM>(card.heading), FALSE);
    HWND bodies[] = {card.content, card.alert, card.field, card.verification};
    for (HWND child : bodies) {
        if (child) SendMessageW(child, WM_SETFONT, reinterpret_cast<WPARAM>(card.body), FALSE);
    }
    for (int index = 0; index < card.spec->choiceCount; ++index) SendMessageW(card.radios[index], WM_SETFONT, reinterpret_cast<WPARAM>(card.body), FALSE);
    for (int index = 0; index < card.spec->count; ++index) SendMessageW(card.buttons[index], WM_SETFONT, reinterpret_cast<WPARAM>(card.body), FALSE);
    bool checks = false;
    for (int row = 0; row < card.spec->rowCount; ++row) {
        RowControls &controls = card.rows[row];
        HWND parts[] = {controls.label, controls.detail, controls.combo, controls.check};
        for (HWND part : parts) {
            if (part) SendMessageW(part, WM_SETFONT, reinterpret_cast<WPARAM>(card.body), FALSE);
        }
        for (HWND segment : controls.segments) {
            if (segment) SendMessageW(segment, WM_SETFONT, reinterpret_cast<WPARAM>(card.body), FALSE);
        }
        checks = checks || card.spec->rows[row].kind == 2;
    }
    if (card.footnote) SendMessageW(card.footnote, WM_SETFONT, reinterpret_cast<WPARAM>(card.body), FALSE);

    int margin = card.scaled(24), width = card.scaled(checks ? 600 : 456), inner = width - 2 * margin;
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
    stack(card.alert, card.body, card.scaled(12));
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
    // form rows: a label column, then the segments or the list; a check box with its detail at a second column wide enough
    // for the longest name the card has room for. They sit in rowsHost, at its coordinates, scrolled by rowsScroll.
    if (card.rowsHost) {
        if (y > margin) y += card.scaled(16);
        int rowsTop = y, checkColumn = card.scaled(176);
        for (int row = 0; row < card.spec->rowCount; ++row) {
            if (card.spec->rows[row].kind != 2) continue;
            int wanted = labelWidth(dc, card.body, card.rows[row].check) + card.scaled(40);
            if (wanted > checkColumn) checkColumn = wanted;
        }
        if (checkColumn > inner * 45 / 100) checkColumn = inner * 45 / 100;
        int tops[maxRows]{}, content = 0;
        for (int row = 0; row < card.spec->rowCount; ++row) {
            int kind = card.spec->rows[row].kind;
            content += row == 0 ? 0 : card.scaled(kind == 2 ? 4 : 10);
            tops[row] = content;
            content += card.scaled(kind == 2 ? 28 : 32);
        }
        // the work area less the caption, the frame and a footer of one row of buttons
        HWND owner = GetWindow(card.dialog, GW_OWNER);
        MONITORINFO monitor{};
        monitor.cbSize = sizeof(monitor);
        GetMonitorInfoW(MonitorFromWindow(owner ? owner : card.dialog, MONITOR_DEFAULTTONEAREST), &monitor);
        int room = (monitor.rcWork.bottom - monitor.rcWork.top) - card.scaled(48) - rowsTop - (3 * margin + height);
        int view = content <= room ? content : (room > card.scaled(96) ? room : card.scaled(96));
        int most = content - view;
        if (card.rowsScroll > most) card.rowsScroll = most;
        if (card.rowsScroll < 0) card.rowsScroll = 0;
        card.rowsContent = content;
        card.rowsView = view;
        for (int row = 0; row < card.spec->rowCount; ++row) {
            const nt_dialog_row &spec = card.spec->rows[row];
            RowControls &controls = card.rows[row];
            int top = tops[row] - card.rowsScroll;
            if (spec.kind == 2) {
                int tall = card.scaled(28);
                MoveWindow(controls.check, margin, top, checkColumn - card.scaled(8), tall, FALSE);
                if (controls.detail) {
                    int detailTall = card.scaled(20);
                    MoveWindow(controls.detail, margin + checkColumn, top + (tall - detailTall) / 2, inner - checkColumn, detailTall, FALSE);
                }
                continue;
            }
            int column = card.scaled(112), tall = card.scaled(32), area = inner - column;
            int labelTall = measure(dc, card.body, controls.label, column - card.scaled(8));
            MoveWindow(controls.label, margin, top + (tall - labelTall) / 2, column - card.scaled(8), labelTall, FALSE);
            if (controls.combo) {
                MoveWindow(controls.combo, margin + column, top, area, card.scaled(300), FALSE);
            } else {
                // each item gets its label's width and an equal share of what is left, so a long label is not cut
                // while a short one has room to spare; labels wider than the row split it by their widths
                int count = spec.optionCount < maxSegments ? spec.optionCount : maxSegments;
                int wanted[maxSegments]{}, total = 0;
                for (int index = 0; index < count; ++index) total += wanted[index] = labelWidth(dc, card.body, controls.segments[index]) + card.scaled(24);
                int left = margin + column, used = 0;
                for (int index = 0; index < count; ++index) {
                    used += wanted[index];
                    int end = total <= area ? used + (area - total) * (index + 1) / count : area * used / total;
                    int right = margin + column + end;
                    MoveWindow(controls.segments[index], left, top, right - left - (index + 1 < count ? 1 : 0), tall, FALSE);
                    left = right;
                }
            }
        }
        MoveWindow(card.rowsHost, 0, rowsTop, width, view, FALSE);
        SCROLLINFO scroll{};
        scroll.cbSize = sizeof(scroll);
        scroll.fMask = SIF_RANGE | SIF_PAGE | SIF_POS;
        scroll.nMax = content - 1;
        scroll.nPage = static_cast<UINT>(view);
        scroll.nPos = card.rowsScroll;
        SetScrollInfo(card.rowsHost, SB_VERT, &scroll, TRUE);
        tipCutRows(card, dc, checkColumn, inner - checkColumn);
        y = rowsTop + view;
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
    int widths[maxButtons]{};
    for (int index = 0; index < count; ++index) widths[index] = equal;
    bool noteAbove = false;
    if (card.footnote) {
        // the footnote takes the footer's left: the buttons keep one shared natural width at the right, each its own
        // width when the shared one leaves the footnote no room, and the footnote goes above them when even that does not
        int natural = card.scaled(96), own = 0, note = labelWidth(dc, card.body, card.footnote) + gap;
        for (int index = 0; index < count; ++index) {
            int wanted = labelWidth(dc, card.body, footer[index]) + card.scaled(32);
            if (wanted < card.scaled(96)) wanted = card.scaled(96);
            widths[index] = wanted;
            own += wanted + (index ? gap : 0);
            if (wanted > natural) natural = wanted;
        }
        if (natural < equal) equal = natural;
        bool shared = count * equal + (count - 1) * gap + note <= inner;
        noteAbove = !shared && own + note > inner;
        for (int index = 0; index < count && (shared || noteAbove); ++index) widths[index] = equal;
    }
    bool fits = true;
    for (int index = 0; index < count; ++index) fits = fits && labelWidth(dc, card.body, footer[index]) + card.scaled(24) <= widths[index];
    ReleaseDC(card.dialog, dc);
    y += margin;
    if (card.footnote && (noteAbove || !fits)) {
        MoveWindow(card.footnote, margin, y, inner, card.scaled(20), FALSE);
        y += card.scaled(20) + gap;
    }
    if (fits) {
        int row = 0;
        for (int index = 0; index < count; ++index) row += widths[index] + (index ? gap : 0);
        x = margin + inner - row;
        for (int index = 0; index < count; ++index) {
            MoveWindow(footer[index], x - room, y - room, widths[index] + 2 * room, height + 2 * room, FALSE);
            x += widths[index] + gap;
        }
        y += height;
    } else {
        for (int index = 0; index < count; ++index, y += height + gap) {
            MoveWindow(footer[index], margin - room, y - room, inner + 2 * room, height + 2 * room, FALSE);
        }
        y -= gap;
    }
    if (card.footnote && fits && !noteAbove) {
        int first = margin + inner;
        for (int index = 0; index < count; ++index) {
            RECT button;
            GetWindowRect(footer[index], &button);
            MapWindowPoints(nullptr, card.dialog, reinterpret_cast<POINT *>(&button), 2);
            if (button.left + room < first) first = button.left + room;
        }
        MoveWindow(card.footnote, margin, y - height + (height - card.scaled(20)) / 2, first - margin - gap, card.scaled(20), FALSE);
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
        if (card.spec->aside && owner && !IsIconic(owner)) {
            left = around.right - frameWidth - card.scaled(32);
            top = around.bottom - frameHeight - card.scaled(32);
        }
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
    // a masked field's default button (Connect) answers only once something is typed, read by length alone
    if (card.secret && card.field && spec.initial >= 0) EnableWindow(card.buttons[spec.initial], GetWindowTextLengthW(card.field) > 0);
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

// changing is the card whose `changed` callback runs now, for nt_dialog_row_update.
Card *changing = nullptr;

// showRow hides or shows every control of `row`; its place in the layout stays.
void showRow(Card &card, int row, bool hidden) {
    RowControls &controls = card.rows[row];
    HWND parts[] = {controls.label, controls.detail, controls.combo, controls.check};
    for (HWND part : parts) {
        if (part) ShowWindow(part, hidden ? SW_HIDE : SW_SHOWNA);
    }
    for (HWND segment : controls.segments) {
        if (segment) ShowWindow(segment, hidden ? SW_HIDE : SW_SHOWNA);
    }
}

// buildRows makes the controls of the spec's form rows, before the footnote and buttons in the tab order.
// addRow makes a row control in the rows' host.
HWND addRow(Card &card, const wchar_t *className, const wchar_t *text, DWORD style, int id) {
    return CreateWindowExW(0, className, text, WS_CHILD | WS_VISIBLE | style, 0, 0, 0, 0, card.rowsHost,
                           reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)), GetModuleHandleW(nullptr), nullptr);
}

void buildRows(Card &card) {
    Spec &spec = *card.spec;
    for (int row = 0; row < spec.rowCount; ++row) {
        const nt_dialog_row &form = spec.rows[row];
        RowControls &controls = card.rows[row];
        int id = firstRowId + row * rowIds;
        DWORD disabled = form.enabled ? 0 : WS_DISABLED;
        if (form.kind == 2) {
            controls.check = addRow(card, L"Button", wide16(form.label), WS_TABSTOP | WS_GROUP | BS_AUTOCHECKBOX | disabled, id);
            controls.checkState.card = &card;
            SetWindowSubclass(controls.check, checkProcedure, cardSubclass, reinterpret_cast<DWORD_PTR>(&controls.checkState));
            if (form.value == 1) SendMessageW(controls.check, BM_SETCHECK, BST_CHECKED, 0);
            if (form.detail && *form.detail) controls.detail = addRow(card, L"Static", wide16(form.detail), SS_LEFT | SS_NOPREFIX | SS_ENDELLIPSIS | SS_NOTIFY, -1);
            if (form.hidden) showRow(card, row, true);
            continue;
        }
        controls.label = addRow(card, L"Static", wide16(form.label), SS_LEFT | SS_NOPREFIX | WS_GROUP, -1);
        if (form.kind == 1) {
            controls.combo = addRow(card, L"ComboBox", L"", WS_TABSTOP | WS_GROUP | WS_VSCROLL | CBS_DROPDOWNLIST | disabled, id);
            for (int index = 0; index < form.optionCount; ++index) {
                SendMessageW(controls.combo, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(wide16(form.options[index])));
            }
            SendMessageW(controls.combo, CB_SETCURSEL, static_cast<WPARAM>(form.value), 0);
            SetWindowTheme(controls.combo, nt_chrome_is_dark() ? L"DarkMode_CFD" : nullptr, nullptr);
            if (form.hidden) showRow(card, row, true);
            continue;
        }
        int count = form.optionCount < maxSegments ? form.optionCount : maxSegments;
        for (int index = 0; index < count; ++index) {
            // the chosen item, else the first, is the group's tab stop, as a radio group's is
            bool stop = form.value == index || (form.value < 0 && index == 0);
            controls.segments[index] = addRow(card, L"Button", wide16(form.options[index]),
                                           BS_AUTORADIOBUTTON | (index == 0 ? WS_GROUP : 0) | (stop ? WS_TABSTOP : 0) | disabled, id + index);
            controls.segmentStates[index].card = &card;
            controls.segmentStates[index].segment = true;
            SetWindowSubclass(controls.segments[index], checkProcedure, cardSubclass,
                              reinterpret_cast<DWORD_PTR>(&controls.segmentStates[index]));
            if (form.value == index) SendMessageW(controls.segments[index], BM_SETCHECK, BST_CHECKED, 0);
        }
        if (form.hidden) showRow(card, row, true);
    }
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
    // rows' statics and the footnote sit on two backgrounds, which Mica's keyed painting does not tell apart
    if (!spec.field && spec.rowCount == 0 && !(spec.footnote && *spec.footnote)) mica::enable(card.dialog, MARGINS{-1, -1, -1, -1});
    DWORD textStyle = SS_LEFT | SS_NOPREFIX | SS_EDITCONTROL;
    if (spec.instruction && *spec.instruction) card.instruction = add(card, L"Static", spec.instruction, textStyle, instructionId);
    if (spec.content && *spec.content) card.content = add(card, L"Static", spec.content, textStyle, contentId);
    if (spec.alert && *spec.alert) card.alert = add(card, L"Static", spec.alert, textStyle, -1);
    HWND texts[] = {card.instruction, card.content, card.alert};
    for (HWND text : texts) {
        if (text) SetWindowSubclass(text, textProcedure, cardSubclass, reinterpret_cast<DWORD_PTR>(&card));
    }
    if (spec.field) {
        card.secret = secretMode.on;
        card.field = add(card, L"Edit", card.secret ? L"" : spec.field, WS_TABSTOP | ES_AUTOHSCROLL | (card.secret ? ES_PASSWORD : 0), fieldId);
        SendMessageW(card.field, EM_SETMARGINS, EC_LEFTMARGIN | EC_RIGHTMARGIN, 0);
        if (card.secret && secretMode.name) nt_access_name(card.field, secretMode.name);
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
    if (spec.rowCount > 0) card.rowsHost = makeRowsHost(card);
    buildRows(card);
    if (spec.footnote && *spec.footnote) card.footnote = add(card, L"Static", spec.footnote, SS_LEFT | SS_NOPREFIX | SS_ENDELLIPSIS, -1);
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
    if (spec.focusRow >= 0 && spec.focusRow < spec.rowCount) {
        const RowControls &row = card.rows[spec.focusRow];
        int value = spec.rows[spec.focusRow].value;
        HWND control = row.combo ? row.combo : row.check;
        if (!control && value >= 0 && value < maxSegments) control = row.segments[value];
        if (control && !spec.rows[spec.focusRow].hidden && spec.rows[spec.focusRow].enabled) first = control;
    }
    if (first) SendMessageW(card.dialog, WM_NEXTDLGCTL, reinterpret_cast<WPARAM>(first), TRUE);
}

void finish(Card &card, int index) {
    Spec &spec = *card.spec;
    if (spec.targets[index]) {
        ShellExecuteW(card.dialog, L"open", spec.targets[index], nullptr, nullptr, SW_SHOWNORMAL);
        return;
    }
    if (card.field && card.secret && index == spec.initial && GetWindowTextLengthW(card.field) == 0) return;
    if (card.field && card.secret) {
        // picked or cancelled, the typed text leaves the control: sealed for an answer, wiped for Cancel
        uint32_t bytes = 0, capacity = 0;
        void *sealed = nt_secret_take(card.field, &bytes, &capacity);
        if (index == spec.cancel) {
            nt_secret_free(sealed, capacity);
        } else {
            *secretMode.sealed = sealed;
            *secretMode.bytes = bytes;
            *secretMode.capacity = capacity;
        }
    } else if (card.field && index != spec.cancel) {
        GetWindowTextW(card.field, spec.answer, spec.capacity);
    }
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

// rowChanged takes a row control's notification into its row's value and tells the caller of a change.
void rowChanged(Card &card, int row, int part, int code) {
    if (row >= card.spec->rowCount) return;
    nt_dialog_row &form = card.spec->rows[row];
    RowControls &controls = card.rows[row];
    int value = form.value;
    if (form.kind == 2 && code == BN_CLICKED) {
        value = SendMessageW(controls.check, BM_GETCHECK, 0, 0) == BST_CHECKED ? 1 : 0;
    } else if (form.kind == 1 && code == CBN_SELCHANGE) {
        value = static_cast<int>(SendMessageW(controls.combo, CB_GETCURSEL, 0, 0));
    } else if (form.kind == 0 && code == BN_CLICKED && part < maxSegments && controls.segments[part]) {
        if (SendMessageW(controls.segments[part], BM_GETCHECK, 0, 0) == BST_CHECKED) value = part;
        // the tab stop follows the chosen item, so Tab comes back to it
        for (int index = 0; index < maxSegments && controls.segments[index]; ++index) {
            LONG style = GetWindowLongW(controls.segments[index], GWL_STYLE);
            SetWindowLongW(controls.segments[index], GWL_STYLE, index == value ? style | WS_TABSTOP : style & ~WS_TABSTOP);
        }
    }
    if (value == form.value) return;
    form.value = value;
    if (!card.spec->changed) return;
    changing = &card;
    card.spec->changed(card.spec->context, row, value);
    changing = nullptr;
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
    case WM_CTLCOLORLISTBOX: {
        // a list row's drop-down
        auto dc = reinterpret_cast<HDC>(wParam);
        SetTextColor(dc, card->text);
        SetBkColor(dc, card->fieldBg);
        return reinterpret_cast<INT_PTR>(card->fieldBrush);
    }
    case WM_CTLCOLORSTATIC:
    case WM_CTLCOLOREDIT: {
        auto dc = reinterpret_cast<HDC>(wParam);
        auto child = reinterpret_cast<HWND>(lParam);
        if (child == card->alert) {
            // AskPanel's destructive and destructiveDark, as a destructive button's label
            SetTextColor(dc, nt_chrome_is_dark() ? RGB(0xFF, 0x63, 0x69) : RGB(0xE5, 0x48, 0x4D));
            SetBkColor(dc, card->contentBg);
            return reinterpret_cast<INT_PTR>(card->contentBrush);
        }
        if (child == card->footnote) {
            SetTextColor(dc, draw::colors(card->footerBg).dim);
            SetBkColor(dc, card->footerBg);
            return reinterpret_cast<INT_PTR>(card->footerBrush);
        }
        for (int row = 0; row < card->spec->rowCount; ++row) {
            if (child != card->rows[row].detail) continue;
            SetTextColor(dc, draw::colors(card->contentBg).dim);
            SetBkColor(dc, card->contentBg);
            return reinterpret_cast<INT_PTR>(card->contentBrush);
        }
        bool field = child == card->field;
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
        if (id >= firstRowId && id < firstRowId + maxRows * rowIds) {
            rowChanged(*card, (id - firstRowId) / rowIds, (id - firstRowId) % rowIds, code);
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
        // a masked field taken down unanswered still leaves no text behind
        if (card->secret && card->field) {
            uint32_t bytes = 0, capacity = 0;
            nt_secret_free(nt_secret_take(card->field, &bytes, &capacity), capacity);
        }
        releaseFonts(*card);
        if (card->contentBrush) DeleteObject(card->contentBrush);
        if (card->fieldBrush) DeleteObject(card->fieldBrush);
        if (card->footerBrush) DeleteObject(card->footerBrush);
        card->contentBrush = card->fieldBrush = card->footerBrush = nullptr;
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
        button(nt::text("shim.ok", L"OK"), IDOK), button(nt::text("shim.cancel", L"Cancel"), IDCANCEL);
        spec.cancel = 1;
        break;
    case MB_YESNO:
        button(nt::text("shim.yes", L"Yes"), IDYES), button(nt::text("shim.no", L"No"), IDNO);
        break;
    case MB_YESNOCANCEL:
        button(nt::text("shim.yes", L"Yes"), IDYES), button(nt::text("shim.no", L"No"), IDNO), button(nt::text("shim.cancel", L"Cancel"), IDCANCEL);
        spec.cancel = 2;
        break;
    default:
        button(nt::text("shim.ok", L"OK"), IDOK);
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
    if (secretMode.on && secretMode.footnote && *secretMode.footnote) spec.footnote = wide(secretMode.footnote);
    if (secretMode.on && secretMode.alert && *secretMode.alert) spec.alert = wide(secretMode.alert);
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

extern "C" int32_t nt_ask_dialog_rows(void *owner, const uint16_t *caption, const uint16_t *instruction, const uint16_t *content,
                                      const uint16_t *const *buttons, int32_t count, int32_t initial, int32_t cancel,
                                      nt_dialog_row *rows, int32_t rowCount, nt_dialog_row_changed changed, void *context, int32_t aside,
                                      const uint16_t *footnote, int32_t token, int32_t focusRow) {
    Spec spec;
    spec.caption = wide(caption);
    spec.instruction = wide(instruction);
    spec.content = wide(content);
    spec.count = count < maxButtons ? count : maxButtons;
    for (int index = 0; index < spec.count; ++index) {
        spec.labels[index] = wide(buttons[index]);
        spec.ids[index] = 100 + index;
    }
    spec.initial = initial;
    spec.cancel = cancel < spec.count ? cancel : -1;
    spec.rows = rows;
    spec.rowCount = rows && rowCount > 0 ? (rowCount < maxRows ? rowCount : maxRows) : 0;
    spec.changed = changed;
    spec.context = context;
    spec.aside = aside != 0;
    spec.footnote = footnote ? wide(footnote) : nullptr;
    spec.token = token;
    spec.focusRow = focusRow;
    return show(owner, spec);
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

extern "C" void nt_ask_dialog_footnote(int32_t token, const uint16_t *text) {
    if (token == 0) return;
    for (int index = 0; index < openCount; ++index) {
        Card *card = openCards[index];
        if (card->spec->token != token || !card->dialog) continue;
        const wchar_t *wideText = text ? reinterpret_cast<const wchar_t *>(text) : L"";
        if (card->footnote) {
            SetWindowTextW(card->footnote, wideText);
        } else if (*wideText) {
            card->footnote = add(*card, L"Static", wideText, SS_LEFT | SS_NOPREFIX | SS_ENDELLIPSIS, -1);
            SendMessageW(card->footnote, WM_SETFONT, reinterpret_cast<WPARAM>(card->body), FALSE);
        }
        place(*card, nullptr);
        InvalidateRect(card->dialog, nullptr, TRUE);
        return;
    }
}

extern "C" void nt_dialog_row_update(int32_t row, const uint16_t *label, int32_t value, int32_t hidden) {
    Card *card = changing;
    if (!card || row < 0 || row >= card->spec->rowCount) return;
    nt_dialog_row &form = card->spec->rows[row];
    RowControls &controls = card->rows[row];
    const wchar_t *text = reinterpret_cast<const wchar_t *>(label);
    if (text) SetWindowTextW(form.kind == 2 ? controls.check : controls.label, text);
    form.value = value;
    if (controls.combo) SendMessageW(controls.combo, CB_SETCURSEL, static_cast<WPARAM>(value), 0);
    if (controls.check) SendMessageW(controls.check, BM_SETCHECK, value == 1 ? BST_CHECKED : BST_UNCHECKED, 0);
    for (int index = 0; index < maxSegments && controls.segments[index]; ++index) {
        SendMessageW(controls.segments[index], BM_SETCHECK, index == value ? BST_CHECKED : BST_UNCHECKED, 0);
    }
    if ((form.hidden != 0) != (hidden != 0)) {
        form.hidden = hidden;
        showRow(*card, row, hidden != 0);
    }
    InvalidateRect(card->dialog, nullptr, TRUE);
}

extern "C" void nt_ask_dialog_rows_reset(int32_t token, nt_dialog_row *rows, int32_t rowCount) {
    if (token == 0) return;
    for (int index = 0; index < openCount; ++index) {
        Card *card = openCards[index];
        if (card->spec->token != token || !card->dialog) continue;
        HWND focused = GetFocus();
        bool rowHadFocus = false;
        for (int row = 0; row < card->spec->rowCount; ++row) {
            RowControls &controls = card->rows[row];
            HWND parts[] = {controls.label, controls.detail, controls.combo, controls.check};
            for (HWND part : parts) {
                if (!part) continue;
                rowHadFocus = rowHadFocus || part == focused;
                DestroyWindow(part);
            }
            for (HWND segment : controls.segments) {
                if (!segment) continue;
                rowHadFocus = rowHadFocus || segment == focused;
                DestroyWindow(segment);
            }
            controls = RowControls{};
        }
        card->spec->rows = rows;
        card->spec->rowCount = rows && rowCount > 0 ? (rowCount < maxRows ? rowCount : maxRows) : 0;
        buildRows(*card);
        // the new rows come before the footnote and the buttons in the tab order, as build() made them
        HWND after = HWND_TOP;
        for (int row = 0; row < card->spec->rowCount; ++row) {
            RowControls &controls = card->rows[row];
            HWND parts[] = {controls.label, controls.check, controls.detail, controls.combo};
            for (HWND part : parts) {
                if (!part) continue;
                SetWindowPos(part, after, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
                after = part;
            }
            for (HWND segment : controls.segments) {
                if (!segment) continue;
                SetWindowPos(segment, after, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
                after = segment;
            }
        }
        RECT now;
        GetWindowRect(card->dialog, &now);
        place(*card, &now);
        if (rowHadFocus) {
            HWND first = nullptr;
            for (int row = 0; row < card->spec->rowCount && !first; ++row) {
                if (!card->spec->rows[row].enabled || card->spec->rows[row].hidden) continue;
                first = card->rows[row].check ? card->rows[row].check : card->rows[row].combo ? card->rows[row].combo : card->rows[row].segments[0];
            }
            if (first) SendMessageW(card->dialog, WM_NEXTDLGCTL, reinterpret_cast<WPARAM>(first), TRUE);
        }
        return;
    }
}

extern "C" void nt_ask_dialog_secret(void **sealed, uint32_t *bytes, uint32_t *capacity, const uint16_t *name,
                                     const uint16_t *footnote, const uint16_t *alert) {
    *sealed = nullptr;
    *bytes = 0;
    *capacity = 0;
    secretMode = SecretMode{true, sealed, bytes, capacity, name, footnote, alert};
}

extern "C" void nt_ask_dialog_secret_end(void) { secretMode = SecretMode{}; }

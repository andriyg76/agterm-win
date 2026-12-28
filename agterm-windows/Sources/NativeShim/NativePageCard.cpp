#include "NativePageCard.h"
#include "NativeShim.h"

#include <stdio.h>

namespace shim {
namespace {

COLORREF color(uint32_t rgb) { return RGB(rgb >> 16 & 0xFF, rgb >> 8 & 0xFF, rgb & 0xFF); }

uint32_t mix(uint32_t a, uint32_t b, double amount) {
  auto channel = [&](int shift) {
    double x = (a >> shift & 0xFF) * amount + (b >> shift & 0xFF) * (1 - amount);
    return static_cast<uint32_t>(x + 0.5) << shift;
  };
  return channel(16) | channel(8) | channel(0);
}

HFONT font(int dpi, int pixels, int weight, const wchar_t *face) {
  return CreateFontW(-MulDiv(pixels, dpi, 96), 0, 0, 0, weight, FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                     CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, face);
}

struct Fonts {
  HFONT glyph, title, detail, button;
  explicit Fonts(int dpi)
      : glyph(font(dpi, 28, FW_NORMAL, L"Segoe MDL2 Assets")), title(font(dpi, 15, FW_SEMIBOLD, L"Segoe UI")),
        detail(font(dpi, 12, FW_NORMAL, L"Segoe UI")), button(font(dpi, 13, FW_NORMAL, L"Segoe UI")) {}
  ~Fonts() {
    DeleteObject(glyph);
    DeleteObject(title);
    DeleteObject(detail);
    DeleteObject(button);
  }
  Fonts(const Fonts &) = delete;
  Fonts &operator=(const Fonts &) = delete;
};

const wchar_t *text(const wchar_t *value) { return value ? value : L""; }

constexpr UINT kWrapped = DT_CENTER | DT_WORDBREAK | DT_NOPREFIX;

PageCardLayout layout(HDC dc, const RECT &area, int dpi, const PageCard &card, const Fonts &fonts) {
  auto px = [dpi](int value) { return MulDiv(value, dpi, 96); };
  int areaWidth = area.right - area.left, areaHeight = area.bottom - area.top;
  int width = areaWidth - 2 * px(24);
  if (width > px(480)) width = px(480);
  if (width < px(40)) width = px(40);
  int left = area.left + (areaWidth - width) / 2;
  HGDIOBJ previous = SelectObject(dc, fonts.title);
  auto measure = [&](HFONT with, const wchar_t *value, UINT flags) {
    RECT box{0, 0, width, 0};
    SelectObject(dc, with);
    DrawTextW(dc, text(value), -1, &box, flags | DT_CALCRECT);
    return box.bottom;
  };
  int glyphHeight = px(32);
  int titleHeight = measure(fonts.title, card.title, kWrapped);
  int detailHeight = card.detail && card.detail[0] ? measure(fonts.detail, card.detail, kWrapped | DT_EDITCONTROL) : 0;
  RECT label{0, 0, 0, 0};
  SelectObject(dc, fonts.button);
  DrawTextW(dc, text(card.button), -1, &label, DT_SINGLELINE | DT_CALCRECT | DT_NOPREFIX);
  SelectObject(dc, previous);
  int buttonWidth = label.right + px(32), buttonHeight = px(30), gap = px(8);
  int total = glyphHeight + gap + titleHeight + (detailHeight ? gap + detailHeight : 0) + px(16) + buttonHeight;
  int top = area.top + (areaHeight - total) / 2;
  if (top < area.top + px(12)) top = area.top + px(12);
  PageCardLayout result{};
  result.glyph = RECT{left, top, left + width, top + glyphHeight};
  top += glyphHeight + gap;
  result.title = RECT{left, top, left + width, top + titleHeight};
  top += titleHeight;
  if (detailHeight) {
    top += gap;
    result.detail = RECT{left, top, left + width, top + detailHeight};
    top += detailHeight;
  }
  top += px(16);
  int buttonLeft = area.left + (areaWidth - buttonWidth) / 2;
  result.button = RECT{buttonLeft, top, buttonLeft + buttonWidth, top + buttonHeight};
  return result;
}

} // namespace

PageCardLayout pageCardLayout(HDC dc, const RECT &area, int dpi, const PageCard &card) {
  Fonts fonts(dpi);
  return layout(dc, area, dpi, card, fonts);
}

PageCardLayout pageCardMeasure(HWND window, const PageCard &card) {
  RECT client{};
  GetClientRect(window, &client);
  HDC dc = GetDC(window);
  PageCardLayout result = pageCardLayout(dc, client, static_cast<int>(GetDpiForWindow(window)), card);
  ReleaseDC(window, dc);
  return result;
}

PageCardLayout pageCardPaint(HDC dc, const RECT &area, int dpi, const PageCard &card) {
  auto px = [dpi](int value) { return MulDiv(value, dpi, 96); };
  Fonts fonts(dpi);
  HBRUSH background = CreateSolidBrush(color(card.background));
  FillRect(dc, &area, background);
  DeleteObject(background);
  PageCardLayout drawn = layout(dc, area, dpi, card, fonts);
  int mode = SetBkMode(dc, TRANSPARENT);
  COLORREF ink = SetTextColor(dc, color(card.foreground));
  HGDIOBJ previousFont = SelectObject(dc, fonts.glyph);
  DrawTextW(dc, L"\xE7BA", 1, &drawn.glyph, DT_CENTER | DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX);
  SelectObject(dc, fonts.title);
  DrawTextW(dc, text(card.title), -1, &drawn.title, kWrapped);
  if (card.detail && card.detail[0]) {
    SelectObject(dc, fonts.detail);
    DrawTextW(dc, card.detail, -1, &drawn.detail, kWrapped | DT_EDITCONTROL);
  }
  HBRUSH fill = CreateSolidBrush(color(mix(card.foreground, card.background, 0.1)));
  HGDIOBJ previousBrush = SelectObject(dc, fill);
  HPEN ring = card.focused ? CreatePen(PS_SOLID, px(2), color(card.foreground)) : nullptr;
  HGDIOBJ previousPen = SelectObject(dc, ring ? static_cast<HGDIOBJ>(ring) : GetStockObject(NULL_PEN));
  RoundRect(dc, drawn.button.left, drawn.button.top, drawn.button.right, drawn.button.bottom, px(6), px(6));
  SelectObject(dc, previousPen);
  SelectObject(dc, previousBrush);
  if (ring) DeleteObject(ring);
  DeleteObject(fill);
  SelectObject(dc, fonts.button);
  DrawTextW(dc, text(card.button), -1, &drawn.button, DT_CENTER | DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX);
  SelectObject(dc, previousFont);
  SetTextColor(dc, ink);
  SetBkMode(dc, mode);
  return drawn;
}

int64_t pageCardPublish(HWND window, const PageCard &card, const RECT &button) {
  nt_panel_element elements[3]{};
  const wchar_t *names[3] = {text(card.title), text(card.detail), text(card.button)};
  int32_t kinds[3] = {NT_PANEL_TEXT, NT_PANEL_TEXT, NT_PANEL_BUTTON};
  for (int i = 0; i < 3; ++i) {
    elements[i].kind = kinds[i];
    elements[i].parent = -1;
    elements[i].name = reinterpret_cast<const uint16_t *>(names[i]);
    elements[i].enabled = 1;
  }
  elements[2].rect[0] = button.left;
  elements[2].rect[1] = button.top;
  elements[2].rect[2] = button.right;
  elements[2].rect[3] = button.bottom;
  return nt_panel_access_set(window, reinterpret_cast<const uint16_t *>(text(card.title)), elements, 3, card.focused ? 2 : -1);
}

void pageCardAnnounce(HWND window, const PageCard &card) {
  wchar_t spoken[640];
  swprintf_s(spoken, L"%ls. %ls", text(card.title), text(card.detail));
  nt_panel_access_notify(window, reinterpret_cast<const uint16_t *>(spoken));
}

} // namespace shim

// The card window: a page host with no failure card of its own (the native text page) shows the same card in this child,
// laid over the page while it failed. It holds the keyboard as a failed WebView2 page's host does (nt_page_keys_off):
// the app's loop runs the session's chords from it (nt_page_card_holds_keys), Tab puts the keys on Reload and Enter or
// Space presses it, a bare Esc or Ctrl+. closes the page, and every other key goes nowhere.
namespace {

struct CardWindow {
  HWND window = nullptr;
  nt_page_card_event_fn events = nullptr;
  void *context = nullptr;
  wchar_t *title = nullptr, *detail = nullptr, *button = nullptr;
  uint32_t foreground = 0xFFFFFF, background = 0x1E1E1E;
  bool focused = false;
  RECT buttonRect{};
  int64_t generation = 0;
};

const wchar_t kCardClass[] = L"agterm-page-card";

CardWindow *cardWindowOf(HWND window) {
  if (!window) return nullptr;
  wchar_t name[32];
  if (!GetClassNameW(window, name, ARRAYSIZE(name)) || wcscmp(name, kCardClass)) return nullptr;
  return reinterpret_cast<CardWindow *>(GetWindowLongPtrW(window, GWLP_USERDATA));
}

shim::PageCard cardOf(CardWindow *card) {
  return shim::PageCard{card->title, card->detail, card->button, card->foreground, card->background,
                        card->focused && GetFocus() == card->window};
}

void publish(CardWindow *card) {
  card->buttonRect = shim::pageCardMeasure(card->window, cardOf(card)).button;
  card->generation = shim::pageCardPublish(card->window, cardOf(card), card->buttonRect);
}

void fire(CardWindow *card, int32_t event) {
  if (card->events) card->events(card->context, event);
}

LRESULT CALLBACK cardProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
  CardWindow *card = reinterpret_cast<CardWindow *>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  if (!card) return DefWindowProcW(hwnd, msg, wParam, lParam);
  switch (msg) {
  case WM_PAINT: {
    PAINTSTRUCT paint{};
    HDC dc = BeginPaint(hwnd, &paint);
    RECT client{};
    GetClientRect(hwnd, &client);
    card->buttonRect = shim::pageCardPaint(dc, client, static_cast<int>(GetDpiForWindow(hwnd)), cardOf(card)).button;
    EndPaint(hwnd, &paint);
    return 0;
  }
  case WM_ERASEBKGND: return 1;
  case WM_SIZE:
  case WM_DPICHANGED_AFTERPARENT:
    if (card->title) publish(card);
    InvalidateRect(hwnd, nullptr, FALSE);
    return 0;
  case WM_LBUTTONDOWN: SetFocus(hwnd); return 0;
  case WM_LBUTTONUP: {
    POINT at{static_cast<short>(LOWORD(lParam)), static_cast<short>(HIWORD(lParam))};
    if (PtInRect(&card->buttonRect, at)) fire(card, NT_PAGE_CARD_RELOAD);
    return 0;
  }
  case WM_GETOBJECT:
    if (card->title) {
      if (LRESULT answer = nt_panel_access_object(hwnd, wParam, lParam)) return answer;
    }
    return DefWindowProcW(hwnd, msg, wParam, lParam);
  case NT_PANEL_ACT:
    if (wParam == 2 && static_cast<int64_t>(lParam) == card->generation) fire(card, NT_PAGE_CARD_RELOAD);
    return 0;
  case WM_SETFOCUS:
  case WM_KILLFOCUS:
    if (card->focused) InvalidateRect(hwnd, &card->buttonRect, FALSE);
    return 0;
  case WM_GETDLGCODE: return DLGC_WANTALLKEYS;
  case WM_KEYDOWN:
  case WM_KEYUP:
  case WM_CHAR:
  case WM_DEADCHAR: {
    if (msg != WM_KEYDOWN) return 0;
    bool repeat = (lParam & (1 << 30)) != 0;
    bool ctrl = GetKeyState(VK_CONTROL) < 0, alt = GetKeyState(VK_MENU) < 0, shift = GetKeyState(VK_SHIFT) < 0;
    if (!ctrl && !alt && wParam == VK_TAB) {
      card->focused = !card->focused;
      publish(card);
      InvalidateRect(hwnd, nullptr, FALSE);
      return 0;
    }
    if (!ctrl && !alt && !repeat && card->focused && (wParam == VK_RETURN || wParam == VK_SPACE)) {
      fire(card, NT_PAGE_CARD_RELOAD);
      return 0;
    }
    bool escape = wParam == VK_ESCAPE && !ctrl && !alt && !shift;
    bool period = wParam == VK_OEM_PERIOD && ctrl && !alt && !shift;
    if (!repeat && (escape || period)) fire(card, NT_PAGE_CARD_ESCAPE);
    return 0;
  }
  case WM_NCDESTROY:
    nt_panel_access_drop(hwnd);
    free(card->title);
    free(card->detail);
    free(card->button);
    SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0);
    delete card;
    return DefWindowProcW(hwnd, msg, wParam, lParam);
  default: break;
  }
  return DefWindowProcW(hwnd, msg, wParam, lParam);
}

bool replace(wchar_t *&slot, const uint16_t *text) {
  const wchar_t *wide = reinterpret_cast<const wchar_t *>(text);
  if (slot && wide && !wcscmp(slot, wide)) return false;
  if (!slot && !wide) return false;
  free(slot);
  slot = wide ? _wcsdup(wide) : nullptr;
  return true;
}

} // namespace

extern "C" void *nt_page_card_create(void *parent, nt_page_card_event_fn events, void *context) {
  static bool registered = false;
  if (!registered) {
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = cardProc;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.lpszClassName = kCardClass;
    wc.hCursor = LoadCursorW(nullptr, MAKEINTRESOURCEW(32512));
    RegisterClassExW(&wc);
    registered = true;
  }
  HWND window = CreateWindowExW(WS_EX_NOPARENTNOTIFY, kCardClass, nullptr, WS_CHILD | WS_CLIPSIBLINGS, 0, 0, 1, 1,
                                static_cast<HWND>(parent), nullptr, GetModuleHandleW(nullptr), nullptr);
  if (!window) return nullptr;
  auto *card = new CardWindow();
  card->window = window;
  card->events = events;
  card->context = context;
  SetWindowLongPtrW(window, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(card));
  return window;
}

extern "C" void nt_page_card_show(void *window, const uint16_t *title, const uint16_t *detail, const uint16_t *button,
                                  uint32_t foreground, uint32_t background) {
  CardWindow *card = cardWindowOf(static_cast<HWND>(window));
  if (!card) return;
  bool was = card->title != nullptr;
  bool changed = replace(card->title, title);
  changed = replace(card->detail, title ? detail : nullptr) || changed;
  changed = replace(card->button, title ? button : nullptr) || changed;
  changed = changed || card->foreground != foreground || card->background != background;
  card->foreground = foreground;
  card->background = background;
  if (!card->title) {
    if (!was) return;
    card->focused = false;
    nt_panel_access_drop(card->window);
    ShowWindow(card->window, SW_HIDE);
    return;
  }
  if (!changed && was) return;
  SetWindowPos(card->window, HWND_TOP, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW);
  publish(card);
  InvalidateRect(card->window, nullptr, FALSE);
  if (!was) shim::pageCardAnnounce(card->window, cardOf(card));
}

extern "C" void nt_page_card_move(void *window, int32_t x, int32_t y, int32_t width, int32_t height) {
  if (!cardWindowOf(static_cast<HWND>(window))) return;
  SetWindowPos(static_cast<HWND>(window), HWND_TOP, x, y, width, height, SWP_NOACTIVATE);
}

extern "C" int32_t nt_page_card_shown(void *window) {
  CardWindow *card = cardWindowOf(static_cast<HWND>(window));
  return card && card->title ? 1 : 0;
}

extern "C" void nt_page_card_focus(void *window) {
  CardWindow *card = cardWindowOf(static_cast<HWND>(window));
  if (card && card->title) SetFocus(card->window);
}

extern "C" int32_t nt_page_card_holds_keys(void *window) { return nt_page_card_shown(window); }

extern "C" void nt_page_card_destroy(void *window) {
  if (cardWindowOf(static_cast<HWND>(window))) DestroyWindow(static_cast<HWND>(window));
}

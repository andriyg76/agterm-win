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

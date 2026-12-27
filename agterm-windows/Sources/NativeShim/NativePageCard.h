#pragma once

// Shim-internal: upstream's failed-page card (HtmlOverlayView.failure), drawn by any page host over a page that shows no
// document. The host owns its keys and its reload; these functions only lay out, paint and publish the card.

#include <windows.h>
#include <stdint.h>

namespace shim {

struct PageCard {
  const wchar_t *title;
  const wchar_t *detail;
  const wchar_t *button;
  uint32_t foreground, background; // 0xRRGGBB
  bool focused;                    // the keys are on the button: it wears a focus ring
};

// PageCardLayout is where the card's parts go in `area`, a host's client pixels
struct PageCardLayout {
  RECT glyph, title, detail, button;
};

PageCardLayout pageCardLayout(HDC dc, const RECT &area, int dpi, const PageCard &card);
// pageCardPaint fills `area` with the card's background and draws the card; it returns the layout it drew
PageCardLayout pageCardPaint(HDC dc, const RECT &area, int dpi, const PageCard &card);
// pageCardMeasure is pageCardLayout for `window`'s own client area, for a host that publishes before it paints
PageCardLayout pageCardMeasure(HWND window, const PageCard &card);
// pageCardPublish makes the card `window`'s UI Automation content: the title and reason as text and the button, element 2,
// whose Invoke posts NT_PANEL_ACT (wParam 2, lParam the generation returned) to `window`
int64_t pageCardPublish(HWND window, const PageCard &card, const RECT &button);
// pageCardAnnounce has a screen reader say the card's title and reason as it appears
void pageCardAnnounce(HWND window, const PageCard &card);

} // namespace shim

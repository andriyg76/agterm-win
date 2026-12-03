#pragma once

// Shim-internal: Windows 11's Mica backdrop behind the cards and Settings' section list (#284). Outside include/ so Swift
// never imports it.

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <uxtheme.h>

namespace mica {

// available is Windows 11 22H2 or later (build 22621, DWMWA_SYSTEMBACKDROP_TYPE) outside High Contrast
bool available();
// enable gives `window` Mica behind its client's `margins` (-1 on every side: all of it) and its caption, false where
// it is not available; the window then paints its backdrop through Keyed
bool enable(HWND window, MARGINS margins);
// on is whether `window`'s top-level window has Mica
bool on(HWND window);

// Keyed paints into a buffer whose pixels left in `key` turn transparent, so Mica shows there, and every other pixel
// opaque: GDI writes no alpha, and on an extended frame its zero alpha would let Mica through text and fills. Without
// Mica on `window` it draws straight to `dc`. Text keeps a `key`-colored fringe, which the backdrop's own tint hides.
class Keyed {
public:
    Keyed(HWND window, HDC dc, const RECT &area, COLORREF key);
    Keyed(const Keyed &) = delete;
    Keyed &operator=(const Keyed &) = delete;
    ~Keyed();
    HDC dc() const { return memory ? memory : target; }

private:
    HDC target;
    HDC memory = nullptr;
    HPAINTBUFFER buffer = nullptr;
    COLORREF key;
};

}  // namespace mica

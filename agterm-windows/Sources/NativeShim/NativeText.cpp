#include "NativeText.h"
#include "NativeChrome.h"
#include "NativeDraw.h"
#include "NativeShim.h"
#include "NativeStrings.h"

#define NOMINMAX
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <richedit.h>
#include <richole.h>
#include <uxtheme.h>
#include <commctrl.h>
#include <ole2.h>
#include <uiautomation.h>
#include <textserv.h>
#include <tom.h>
#include <wincodec.h>
#include <shlwapi.h>

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

#ifndef WM_DPICHANGED_AFTERPARENT
#define WM_DPICHANGED_AFTERPARENT 0x02E3
#endif

// No C++ standard library here: the hosted MSVC STL refuses Swift's Clang (STL1000).
namespace {

template <typename T> T lesser(T a, T b) { return a < b ? a : b; }
template <typename T> T greater(T a, T b) { return a < b ? b : a; }

// Buffer is a growable array of plain values, std::vector's part this file needs
template <typename T> class Buffer {
public:
    Buffer() = default;
    Buffer(const Buffer &) = delete;
    Buffer &operator=(const Buffer &) = delete;
    ~Buffer() { free(items); }
    size_t size() const { return count; }
    bool empty() const { return count == 0; }
    T *data() { return items; }
    const T *data() const { return items; }
    T &operator[](size_t index) { return items[index]; }
    const T &operator[](size_t index) const { return items[index]; }
    void clear() { count = 0; }
    void reserve(size_t wanted) {
        if (wanted <= capacity) return;
        size_t grown = greater<size_t>(wanted, capacity * 2);
        T *moved = static_cast<T *>(realloc(items, grown * sizeof(T)));
        if (!moved) return;
        items = moved;
        capacity = grown;
    }
    void assign(const T *from, size_t length) {
        count = 0;
        reserve(length);
        if (capacity < length) return;
        if (length) memcpy(items, from, length * sizeof(T));
        count = length;
    }
    void push_back(T value) {
        reserve(count + 1);
        if (count < capacity) items[count++] = value;
    }

private:
    T *items = nullptr;
    size_t count = 0, capacity = 0;
};

// Run is one SGR-styled stretch of the text: colors as 0xRRGGBB, kNoColor for the page's own
const uint32_t kNoColor = 0xFFFFFFFF;
struct Run {
    LONG start, length;
    uint32_t foreground, background;
    int32_t flags;  // 1 bold, 2 italic
};

// upperBound is the index of the first value above `value`, lowerBound of the first not below it, in a sorted buffer
template <typename T> size_t upperBound(const Buffer<T> &sorted, T value) {
    size_t low = 0, high = sorted.size();
    while (low < high) {
        size_t mid = (low + high) / 2;
        if (sorted[mid] <= value) low = mid + 1; else high = mid;
    }
    return low;
}
template <typename T> size_t lowerBound(const Buffer<T> &sorted, T value) {
    size_t low = 0, high = sorted.size();
    while (low < high) {
        size_t mid = (low + high) / 2;
        if (sorted[mid] < value) low = mid + 1; else high = mid;
    }
    return low;
}

// tom.h declares ITextDocument2 without the IID's definition, which lives in no import library the build links
const GUID kTextDocument2 = {0xC241F5E0, 0x7206, 0x11D8, {0xA2, 0xC7, 0x00, 0xA0, 0xD1, 0xD6, 0xC6, 0xB3}};

using CreateTextServicesFn = HRESULT(WINAPI *)(IUnknown *, ITextHost *, IUnknown **);

// Services is what msftedit.dll exports for windowless use; it stays loaded for the process.
struct Services {
    CreateTextServicesFn create = nullptr;
    const IID *textServices = nullptr;
    const IID *textHost = nullptr;
    const IID *textHost2 = nullptr;
    const IID *uiaOverrides = nullptr;
};

const Services &services() {
    static Services loaded = [] {
        Services s;
        HMODULE module = LoadLibraryExW(L"msftedit.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
        if (!module) return s;
        s.create = reinterpret_cast<CreateTextServicesFn>(GetProcAddress(module, "CreateTextServices"));
        s.textServices = reinterpret_cast<const IID *>(GetProcAddress(module, "IID_ITextServices"));
        s.textHost = reinterpret_cast<const IID *>(GetProcAddress(module, "IID_ITextHost"));
        s.textHost2 = reinterpret_cast<const IID *>(GetProcAddress(module, "IID_ITextHost2"));
        s.uiaOverrides = reinterpret_cast<const IID *>(GetProcAddress(module, "IID_IRicheditUiaOverrides"));
        if (!s.textServices || !s.textHost) s.create = nullptr;
        return s;
    }();
    return loaded;
}

COLORREF colorref(uint32_t rgb) { return RGB((rgb >> 16) & 0xFF, (rgb >> 8) & 0xFF, rgb & 0xFF); }

// kAppend carries the next part of a long text into the page, so the first screen paints before the rest is laid in
const UINT kAppend = WM_APP + 1;
// kBars lays the text out again once RichEdit shows or hides one of the page's scroll bars, outside RichEdit's own call
const UINT kBars = WM_APP + 2;
// kStyle colors the next slice of a long text's runs; kSlice is a slice's most milliseconds on the UI thread
const UINT kStyle = WM_APP + 3;
const UINT kStyleView = WM_APP + 4;
const double kSlice = 20;
// kStyleTimer and kAppendTimer carry the next slice when input waits: a posted message goes before keys and clicks, so slices posted
// back to back kept Ctrl+plus and Ctrl+0 out until a long text was colored (text-page-zoom), and a timer comes after them
const UINT_PTR kStyleTimer = 0x5A17, kAppendTimer = 0x5A18;

// barLayout lays `text` out for the bar in `font`'s face, which GDI interop resolves as GDI does, aligned in `width` x
// `height` as DrawText's `format` would: null without DirectWrite
IDWriteTextLayout *barLayout(HFONT font, const wchar_t *text, float width, float height, UINT format) {
    IDWriteFactory *dwrite = draw::writer();
    LOGFONTW logical{};
    if (!dwrite || !font || !text || !GetObjectW(font, sizeof logical, &logical)) return nullptr;
    IDWriteGdiInterop *interop = nullptr;
    if (FAILED(dwrite->GetGdiInterop(&interop))) return nullptr;
    IDWriteFont *resolved = nullptr;
    HRESULT found = interop->CreateFontFromLOGFONT(&logical, &resolved);
    interop->Release();
    if (FAILED(found)) return nullptr;
    wchar_t family[LF_FACESIZE * 2] = L"";
    IDWriteFontFamily *group = nullptr;
    if (SUCCEEDED(resolved->GetFontFamily(&group))) {
        IDWriteLocalizedStrings *names = nullptr;
        if (SUCCEEDED(group->GetFamilyNames(&names))) {
            UINT32 index = 0;
            BOOL exists = FALSE;
            if (FAILED(names->FindLocaleName(L"en-us", &index, &exists)) || !exists) index = 0;
            if (FAILED(names->GetString(index, family, LF_FACESIZE * 2))) family[0] = 0;
            names->Release();
        }
        group->Release();
    }
    // GDI's negative height is the em size, and the painter draws at 96 DPI, so its pixels are DirectWrite's DIPs
    float size = static_cast<float>(logical.lfHeight < 0 ? -logical.lfHeight : logical.lfHeight);
    IDWriteTextFormat *shape = nullptr;
    HRESULT formed = family[0] ? dwrite->CreateTextFormat(family, nullptr, resolved->GetWeight(), resolved->GetStyle(),
                                                         resolved->GetStretch(), size, L"", &shape)
                               : E_FAIL;
    resolved->Release();
    if (FAILED(formed)) return nullptr;
    shape->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
    shape->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
    shape->SetTextAlignment((format & DT_CENTER) ? DWRITE_TEXT_ALIGNMENT_CENTER
                            : (format & DT_RIGHT) ? DWRITE_TEXT_ALIGNMENT_TRAILING
                                                  : DWRITE_TEXT_ALIGNMENT_LEADING);
    if (format & DT_END_ELLIPSIS) {
        IDWriteInlineObject *sign = nullptr;
        if (SUCCEEDED(dwrite->CreateEllipsisTrimmingSign(shape, &sign))) {
            DWRITE_TRIMMING trimming = {DWRITE_TRIMMING_GRANULARITY_CHARACTER, 0, 0};
            shape->SetTrimming(&trimming, sign);
            sign->Release();
        }
    }
    IDWriteTextLayout *layout = nullptr;
    if (FAILED(dwrite->CreateTextLayout(text, static_cast<UINT32>(wcslen(text)), shape, greater(width, 0.0f), greater(height, 0.0f),
                                        &layout))) {
        layout = nullptr;
    }
    shape->Release();
    return layout;
}

// barExtent is how wide `text` draws in the bar: DirectWrite's width when it draws there, GDI's through `dc` otherwise
SIZE barExtent(HDC dc, HFONT font, const wchar_t *text) {
    SIZE size{};
    if (IDWriteTextLayout *layout = barLayout(font, text, 1e6f, 1e4f, DT_LEFT)) {
        DWRITE_TEXT_METRICS metrics{};
        if (SUCCEEDED(layout->GetMetrics(&metrics))) {
            size.cx = static_cast<LONG>(metrics.widthIncludingTrailingWhitespace + 0.999f);
            size.cy = static_cast<LONG>(metrics.height + 0.999f);
        }
        layout->Release();
        if (size.cx > 0) return size;
    }
    HGDIOBJ old = SelectObject(dc, font);
    GetTextExtentPoint32W(dc, text, static_cast<int>(wcslen(text)), &size);
    SelectObject(dc, old);
    return size;
}
// kField is the Find field's subclass id: the page's chords and Ctrl+F reach the page from it
const UINT_PTR kField = 0x7E57;
#ifndef SES_HIDEGRIDLINES
#define SES_HIDEGRIDLINES 0x00020000
#endif
inline int GET_X_LPARAM_(LPARAM l) { return static_cast<int>(static_cast<short>(LOWORD(l))); }
inline int GET_Y_LPARAM_(LPARAM l) { return static_cast<int>(static_cast<short>(HIWORD(l))); }
// the bar's buttons, for hit testing and hover
enum Button { kNone = -1, kWrap, kPrevious, kNext, kClose, kFollow, kExpand, kHeadings };

// kChunk is how many UTF-16 units one part holds: a part costs RichEdit ~15 ms, short enough to keep the window answering
const size_t kChunk = 64 * 1024;
// MarkdownRTF.unit: a markdown page's RTF is written this many times page.css's size, and zoomed back
const int kMarkdownUnit = 2;
// page.css's inline code padding, 0.35em of its 0.87em, in CSS pixels
const double kCodePad = 0.35 * 15 * 0.87;

int CALLBACK fontFound(const LOGFONTW *, const TEXTMETRICW *, DWORD, LPARAM found) {
    *reinterpret_cast<bool *>(found) = true;
    return 0;
}

bool installed(const wchar_t *face, size_t length) {
    if (length == 0 || length >= LF_FACESIZE) return false;
    LOGFONTW font{};
    font.lfCharSet = DEFAULT_CHARSET;
    wcsncpy_s(font.lfFaceName, face, length);
    bool found = false;
    HDC screen = GetDC(nullptr);
    EnumFontFamiliesExW(screen, &font, fontFound, reinterpret_cast<LPARAM>(&found), 0);
    ReleaseDC(nullptr, screen);
    return found;
}

int32_t modifiers() {
    return (GetKeyState(VK_SHIFT) < 0 ? 1 : 0) | (GetKeyState(VK_CONTROL) < 0 ? 2 : 0) | (GetKeyState(VK_MENU) < 0 ? 4 : 0);
}

class Page;
class Access;
LRESULT CALLBACK pageProcedure(HWND window, UINT message, WPARAM wParam, LPARAM lParam);

class Page final : public ITextHost2 {
public:
    HWND window = nullptr;
    ITextServices *text = nullptr;
    ITextDocument2 *document = nullptr;
    nt_text_event_fn events = nullptr;
    void *context = nullptr;
    CHARFORMATW charFormat{};
    PARAFORMAT2 paraFormat{};
    COLORREF background = RGB(30, 30, 30), foreground = RGB(220, 220, 220), gutterColor = RGB(120, 120, 120);
    COLORREF bandColor = RGB(70, 60, 20), ruleColor = RGB(60, 60, 60);
    wchar_t face[LF_FACESIZE] = L"Consolas";
    double points = 10;
    HFONT gutterFont = nullptr;
    // text.css's layout: the numbers end `ruleX` from the left, where the gutter's rule runs, and the text starts at
    // `gutterWidth`, both counting its 16px padding; every line is 20px at actual size, below a 12px top padding
    int ruleX = 0;
    int gutterWidth = 0;
    UINT formattedDpi = 0;
    bool wrap = false;
    bool readOnly = true;
    // the text set last, as RichEdit holds it ('\r' between lines), how much of it is in the page, and where its lines
    // start; the gutter numbers those
    Buffer<wchar_t> content;
    size_t appended = 0;
    Buffer<LONG> lineStarts;
    bool gutter = false;
    int targetLine = 0;
    bool targetShown = false;
    // held is the centred target line's offset, kept centred against a later layout that snaps the view back to a line
    // boundary and drops showTarget's pixels, and against a new size, DPI or zoom (keepHeld); -1 once the user moves the
    // view, or after a few tries at one size
    LONG held = -1;
    int heldScroll = 0, heldTries = 0, heldSize = 0;
    int generation = 0;
    // the bar: Find's field, the state Swift draws in it, and its buttons' places
    HWND field = nullptr;
    bool settingField = false;
    bool wrapped = false;
    wchar_t counter[64] = L"";
    bool hasMatches = false, hasQuery = false;
    RECT buttons[6] = {};
    // a JSON Lines, CSV or TSV page's Expand after Wrap: its caption, empty on any other page
    wchar_t expandCaption[24] = L"";
    // a markdown page's Headings button: the current heading and its place, "3/8"; no button while empty
    wchar_t headingName[160] = L"", headingPlace[16] = L"";
    // the file line each shown line starts, 0 for a line that continues one: an expanded page's gutter
    Buffer<int32_t> numbers;
    // a log's bar: Follow before Wrap, and its notes (clipped, waiting, unreadable) between them
    bool log = false, following = false;
    wchar_t notes[96] = L"";
    RECT notesRect{};
    COLORREF amber = RGB(217, 180, 90);
    RECT box{};
    int hot = kNone;
    HFONT barFont = nullptr, countFont = nullptr, headerFont = nullptr;
    // an expanded table's first row, pinned under the bar once the view leaves the top, as text.js's header strip
    bool header = false;
    // painted is the generation whose first paint with text was reported, NT_TEXT_PAINTED
    int painted = -1;
    // bars are the vertical and horizontal scroll bars RichEdit wants shown; grabbed is the one whose thumb the pointer
    // drags (-1 for none) and grip where on the thumb it holds it; hotBar the one under the pointer
    bool bars[2] = {false, false};
    // styleStarted is when the runs being applied arrived, 0 once all are in; stylePosted that a kStyle slice waits
    double styleStarted = 0;
    bool stylePosted = false, viewPosted = false;
    int grabbed = -1, grip = 0, hotBar = -1;
    // the page in UI Automation: a pane named for its file, holding RichEdit's own document provider
    Access *access = nullptr;
    // the matches Find shows and the current one, whose text RichEdit draws in the current match's color
    Buffer<LONG> matchStarts, matchLengths;
    int current = -1;
    LONG currentStart = -1, currentLength = 0;
    // the text's SGR runs, and how far into the text they are applied: a part appended later takes its own
    Buffer<Run> runs;
    size_t styled = 0;
    COLORREF matchColor = RGB(90, 80, 40), currentColor = RGB(217, 180, 90), currentText = RGB(0, 0, 0);
    // a markdown page (#862 step 2): RTF in a centred column, zoomed by EM_SETZOOM, its own colors kept under the
    // current match in savedColors
    bool markdown = false;
    Buffer<long> savedColors;
    LONG headingNameWidth = 0, headingPlaceWidth = 0;
    // the markdown column's width in pixels when NT_TEXT_COLUMN last went out
    LONG columnWidth = -1;
    // a markdown page's links (HYPERLINK fields) and inline code (MarkdownRTF spaces it by one twip), as start and end
    // pairs in document order: RichEdit fills a highlight to the whole line, so the page draws code's tint itself
    Buffer<LONG> linkRanges, codeRanges;
    // the paragraphs MarkdownRTF marks: a heading (its style for UI Automation), and what page.css
    // draws round a paragraph and RichEdit does not, a quote's bar, an hr, a code block's tint
    enum class Decor { heading, quote, line, code };
    struct Block {
        LONG start, end;  // the first character and the last paragraph's end
        Decor kind;
        int level;        // a heading's, 1 to 6
    };
    Buffer<Block> blocks;
    COLORREF decorRule = 0, accentColor = 0, tintColor = 0;
    POINT pressedAt = {-1, -1};

    UINT dpi() const { return window ? GetDpiForWindow(window) : 96; }
    int scaled(int length) const { return MulDiv(length, static_cast<int>(dpi()), 96); }

    void report(int32_t event, int32_t a = 0, int32_t b = 0) {
        if (events) events(context, event, a, b);
    }

    LRESULT send(UINT message, WPARAM wParam, LPARAM lParam) {
        LRESULT result = 0;
        if (text) text->TxSendMessage(message, wParam, lParam, &result);
        return result;
    }

    // applyFormat gives the text the page's font at the window's DPI: RichEdit measures twips against the DC it draws
    // into, whose logical DPI is the system's, not the monitor's this window is on
    void applyFormat() {
        HDC screen = GetDC(nullptr);
        int logical = GetDeviceCaps(screen, LOGPIXELSY);
        ReleaseDC(nullptr, screen);
        charFormat.cbSize = sizeof charFormat;
        charFormat.dwMask = CFM_FACE | CFM_SIZE | CFM_COLOR | CFM_CHARSET | CFM_BOLD | CFM_ITALIC;
        charFormat.dwEffects = 0;
        formattedDpi = dpi();
        charFormat.yHeight = static_cast<LONG>(points * 20 * dpi() / greater(logical, 1) + 0.5);
        charFormat.crTextColor = foreground;
        charFormat.bCharSet = DEFAULT_CHARSET;
        wcscpy_s(charFormat.szFaceName, face);
        if (markdown) {
            // the RTF carries every format, written at kMarkdownUnit times page.css's size; a new default format would
            // replace them, so a zoom or a move to another scale is EM_SETZOOM alone
            charFormat.yHeight = 225 * kMarkdownUnit;
            wcscpy_s(charFormat.szFaceName, L"Arial");
            formattedDpi = dpi();
            double scale = points / 9.75 * dpi() / greater(logical, 1) / kMarkdownUnit;
            send(EM_SETZOOM, static_cast<WPARAM>(scale * 10000 + 0.5), 10000);
            layoutGutter();
        }
        paraFormat.cbSize = sizeof paraFormat;
        paraFormat.dwMask = PFM_ALIGNMENT | PFM_LINESPACING;
        paraFormat.wAlignment = PFA_LEFT;
        paraFormat.bLineSpacingRule = 4;  // exactly dyLineSpacing twips: text.css's 20px line is 15pt, 300 twips at 13px text
        paraFormat.dyLineSpacing = static_cast<LONG>(points * 20 / 13 * 20 * dpi() / greater(logical, 1) + 0.5);
        if (text && !markdown) {
            text->OnTxPropertyBitsChange(TXTBIT_CHARFORMATCHANGE | TXTBIT_PARAFORMATCHANGE,
                                         TXTBIT_CHARFORMATCHANGE | TXTBIT_PARAFORMATCHANGE);
            padTop();
        }
        if (gutterFont) DeleteObject(gutterFont);
        gutterFont = CreateFontW(-static_cast<int>(points * dpi() / 72 + 0.5), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE,
                                 DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, FIXED_PITCH, face);
        if (barFont) DeleteObject(barFont);
        if (countFont) DeleteObject(countFont);
        if (headerFont) DeleteObject(headerFont);
        headerFont = CreateFontW(-static_cast<int>(points * dpi() / 72 + 0.5), 0, 0, 0, FW_BOLD, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
                                 OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, FIXED_PITCH, face);
        // text.css: the bar's 12px mono, the counter's 11px system font
        barFont = CreateFontW(-css(12), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                              CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, FIXED_PITCH, face);
        countFont = CreateFontW(-css(11), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                                CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, L"Segoe UI");
        // the Find field zooms with the page, as text.css's bar does
        if (field) nt_find_bar_set_dpi(field, static_cast<int>(dpi() * points / 9.75 + 0.5));
        layoutGutter();
        layoutBar();
        placeAccess();
        InvalidateRect(window, nullptr, FALSE);
    }

    void placeAccess();

    // layoutBar places the Wrap button at the bar's left and Find's box at its right, as text.css lays them out
    void layoutBar() {
        RECT client;
        GetClientRect(window, &client);
        int height = barHeight();
        SIZE label{};
        if (barFont) {
            HDC dc = GetDC(window);
            label = barExtent(dc, barFont, nt::text("shim.wrapOff", L"Wrap: off"));
            ReleaseDC(window, dc);
        }
        int buttonHeight = css(22), buttonTop = (height - 1 - buttonHeight) / 2;
        int left = css(6);
        // text.js prepends Wrap after the log's controls, so Wrap comes first, then Follow and the notes
        buttons[kWrap] = {left, buttonTop, left + label.cx + css(18), buttonTop + buttonHeight};
        if (markdown) buttons[kWrap] = {left, buttonTop, left, buttonTop + buttonHeight};
        left = buttons[kWrap].right + css(8);
        buttons[kFollow] = {};
        notesRect = {};
        if (log && barFont) {
            HDC dc = GetDC(window);
            SIZE follow = barExtent(dc, barFont, followCaption()), note{};
            if (notes[0]) note = barExtent(dc, barFont, notes);
            ReleaseDC(window, dc);
            buttons[kFollow] = {left, buttonTop, left + follow.cx + css(18), buttonTop + buttonHeight};
            left = buttons[kFollow].right + css(8);
            if (notes[0]) {
                notesRect = {left, buttonTop, left + note.cx, buttonTop + buttonHeight};
                left = notesRect.right + css(8);
            }
        }
        buttons[kExpand] = {};
        if (expandCaption[0] && barFont) {
            HDC dc = GetDC(window);
            SIZE size = barExtent(dc, barFont, expandCaption);
            ReleaseDC(window, dc);
            int at = buttons[kWrap].right + css(8);
            buttons[kExpand] = {at, buttonTop, at + size.cx + css(18), buttonTop + buttonHeight};
        }
        buttons[kHeadings] = {};
        if (markdown && headingName[0] && barFont && countFont) {
            HDC dc = GetDC(window);
            SIZE name = barExtent(dc, barFont, headingName), place = barExtent(dc, countFont, headingPlace);
            ReleaseDC(window, dc);
            // text.css caps the name at 320px and ends it with an ellipsis
            headingNameWidth = lesser<LONG>(name.cx, css(320));
            headingPlaceWidth = place.cx;
            int at = css(6);
            buttons[kHeadings] = {at, buttonTop, at + css(9) + headingNameWidth + css(6) + headingPlaceWidth + css(6) + css(10) + css(9),
                                  buttonTop + buttonHeight};
        }
        int boxHeight = css(26), boxWidth = css(302), boxTop = (height - 1 - boxHeight) / 2;
        int right = client.right - css(6);
        box = {greater<LONG>(right - boxWidth, greater(greater(greater(buttons[kWrap].right, buttons[kExpand].right), buttons[kHeadings].right),
                                                   greater(buttons[kFollow].right, notesRect.right)) + css(12)), boxTop, right,
               boxTop + boxHeight};
        int icon = css(12), middle = (box.top + box.bottom) / 2;
        int x = box.right - css(7) - icon;
        // arrays, not braced lists: a range-for over one needs <initializer_list>
        const int rightToLeft[] = {kClose, kNext, kPrevious};
        for (int button : rightToLeft) {
            buttons[button] = {x - css(2), middle - icon / 2 - css(2), x + icon + css(2), middle + icon / 2 + css(2)};
            x -= icon + css(8);
        }
        if (field) {
            int left = box.left + css(11) + icon + css(8);
            int fieldHeight = css(18);
            SetWindowPos(field, nullptr, left, middle - fieldHeight / 2, css(120), fieldHeight, SWP_NOZORDER | SWP_NOACTIVATE);
        }
    }

    const wchar_t *followCaption() const { return following ? nt::text("shim.followOn", L"Follow: on") : nt::text("shim.followPaused", L"Follow: paused - Resume"); }

    int buttonAt(int x, int y) const {
        for (int button = kWrap; button <= kHeadings; button++) {
            const RECT &rect = buttons[button];
            if (x >= rect.left && x < rect.right && y >= rect.top && y < rect.bottom) return button;
        }
        return kNone;
    }

    bool enabled(int button) const {
        if (button == kPrevious || button == kNext) return hasMatches;
        if (button == kClose) return hasQuery;
        if (button == kFollow) return log;
        if (button == kExpand) return expandCaption[0] != 0;
        if (button == kHeadings) return markdown && headingName[0] != 0;
        return button == kWrap && !markdown;
    }

    void press(int button) {
        if (!enabled(button)) return;
        switch (button) {
        case kWrap: report(NT_TEXT_WRAP); break;
        case kPrevious: report(NT_TEXT_STEP, -1); break;
        case kNext: report(NT_TEXT_STEP, 1); break;
        case kClose: report(NT_TEXT_CLEAR); break;
        case kFollow: report(NT_TEXT_FOLLOW); break;
        case kExpand: report(NT_TEXT_EXPAND); break;
        case kHeadings: report(NT_TEXT_HEADINGS); break;
        default: break;
        }
    }

    void paintBar(HDC dc, const RECT &client) {
        RECT bar = {0, 0, client.right, barHeight()};
        COLORREF rule = ruleColor, tint = draw::mix(background, foreground, 0.05);
        COLORREF boxBorder = draw::mix(background, foreground, 0.18);
        // the labels go through the painter's DirectWrite: GDI text here drew a stray box at 100% after a heading change,
        // whatever the string, flags or font object (#862), and GDI only draws where Direct2D is missing
        struct Label {
            HFONT font;
            COLORREF color;
            const wchar_t *text;
            RECT rect;
            UINT format;
        };
        Label labels[12];
        int count = 0;
        auto add = [&](HFONT font, COLORREF color, const wchar_t *text, const RECT &rect, UINT format) {
            if (count < 12 && font && text && text[0]) {
                labels[count++] = {font, color, text, rect, format | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX};
            }
        };
        if (!markdown) add(barFont, foreground, wrapped ? nt::text("shim.wrapOn", L"Wrap: on") : nt::text("shim.wrapOff", L"Wrap: off"), buttons[kWrap], DT_CENTER);
        if (expandCaption[0]) add(barFont, foreground, expandCaption, buttons[kExpand], DT_CENTER);
        if (enabled(kHeadings)) {
            const RECT &button = buttons[kHeadings];
            RECT name = {button.left + css(9), button.top, button.left + css(9) + headingNameWidth, button.bottom};
            add(barFont, foreground, headingName, name, DT_LEFT | DT_END_ELLIPSIS);
            RECT place = {name.right + css(6), button.top, name.right + css(6) + headingPlaceWidth, button.bottom};
            add(countFont, gutterColor, headingPlace, place, DT_LEFT);
            int chevron = css(10);
            RECT down = {place.right + css(6), (button.top + button.bottom - chevron) / 2, place.right + css(6) + chevron,
                         (button.top + button.bottom + chevron) / 2 + 1};
            add(draw::glyphs(window, chevron), foreground, L"\xE70D", down, DT_CENTER);
        }
        if (log) {
            // text.css: a paused log's button takes color 11
            add(barFont, following ? foreground : amber, followCaption(), buttons[kFollow], DT_CENTER);
            if (notes[0]) add(barFont, gutterColor, notes, notesRect, DT_LEFT);
        }
        int icon = css(12), middle = (box.top + box.bottom) / 2;
        HFONT glyphs = draw::glyphs(window, icon);
        RECT magnifier = {box.left + css(11), middle - icon / 2, box.left + css(11) + icon, middle + icon / 2 + 1};
        add(glyphs, draw::mix(background, foreground, 0.7), L"\xE721", magnifier, DT_CENTER);
        RECT tally = {box.left + css(11) + icon + css(8) + css(120) + css(8), box.top, 0, box.bottom};
        tally.right = tally.left + css(76);
        add(countFont, draw::mix(background, foreground, 0.7), counter, tally, DT_RIGHT | DT_END_ELLIPSIS);
        const wchar_t *codes[] = {nullptr, L"\xE70E", L"\xE70D", L"\xE711"};
        const int searchButtons[] = {kPrevious, kNext, kClose};
        for (int button : searchButtons) {
            double share = enabled(button) ? (hot == button ? 1.0 : 0.8) : 0.32;
            add(glyphs, draw::mix(background, foreground, share), codes[button], buttons[button], DT_CENTER);
        }
        bool drawn[12] = {};
        {
            draw::Painter painter(dc, bar);
            painter.fill(bar, background);
            painter.fill({0, bar.bottom - 1, bar.right, bar.bottom}, rule);
            if (!markdown) painter.round(buttons[kWrap], static_cast<float>(css(4)), tint, rule, 1);
            if (log) painter.round(buttons[kFollow], static_cast<float>(css(4)), tint, rule, 1);
            if (expandCaption[0]) painter.round(buttons[kExpand], static_cast<float>(css(4)), tint, rule, 1);
            if (enabled(kHeadings)) painter.round(buttons[kHeadings], static_cast<float>(css(4)), tint, rule, 1);
            painter.round(box, static_cast<float>(css(8)), background, boxBorder, 1);
            for (int at = 0; at < count; at++) {
                const Label &label = labels[at];
                IDWriteTextLayout *layout = barLayout(label.font, label.text, static_cast<float>(label.rect.right - label.rect.left),
                                                      static_cast<float>(label.rect.bottom - label.rect.top), label.format);
                if (!layout) continue;
                drawn[at] = painter.text(layout, static_cast<float>(label.rect.left), static_cast<float>(label.rect.top), label.color);
                layout->Release();
            }
            painter.end();
        }
        for (int at = 0; at < count; at++) {
            if (!drawn[at]) draw::label(dc, labels[at].font, labels[at].color, labels[at].text, labels[at].rect, labels[at].format);
        }
    }

    // layoutGutter sizes the gutter for the text's last line number, in the gutter's font
    void layoutGutter() {
        if (markdown) {
            RECT client;
            GetClientRect(window, &client);
            RECT area = column(client);
            int left = area.left;
            // the RTF's tables are as wide as the column it was laid out for: another width wants another layout
            if (area.right - area.left != columnWidth) {
                columnWidth = area.right - area.left;
                report(NT_TEXT_COLUMN);
            }
            if (left == gutterWidth && ruleX == 0) return;
            ruleX = 0;
            gutterWidth = left;
            placeAccess();
            if (text) text->OnTxPropertyBitsChange(TXTBIT_CLIENTRECTCHANGE, TXTBIT_CLIENTRECTCHANGE);
            return;
        }
        int rule = 0;
        if (gutter && gutterFont) {
            HDC dc = GetDC(window);
            HGDIOBJ old = SelectObject(dc, gutterFont);
            wchar_t widest[24];
            size_t most = lineStarts.size();
            if (!numbers.empty()) {
                most = 0;
                for (size_t at = 0; at < numbers.size(); at++) most = greater(most, static_cast<size_t>(greater(numbers[at], 0)));
            }
            int digits = swprintf_s(widest, L"%zu", greater<size_t>(most, 1));
            for (int at = 0; at < digits; at++) widest[at] = L'0';
            SIZE size{};
            GetTextExtentPoint32W(dc, widest, greater(digits, 0), &size);
            SelectObject(dc, old);
            ReleaseDC(window, dc);
            rule = size.cx + 2 * padding();
        }
        int width = gutter ? rule + 1 + padding() : padding();
        if (width == gutterWidth && rule == ruleX) return;
        ruleX = rule;
        gutterWidth = width;
        placeAccess();
        if (text) text->OnTxPropertyBitsChange(TXTBIT_CLIENTRECTCHANGE, TXTBIT_CLIENTRECTCHANGE);
    }

    POINT position(LONG offset) {
        POINTL point{};
        send(EM_POSFROMCHAR, reinterpret_cast<WPARAM>(&point), offset);
        // EM_POSFROMCHAR reports the first line from the top of padTop's space before it, which is not the line's
        if (!markdown && offset >= 0 && appended > 0 && (lineStarts.size() < 2 || offset < lineStarts[1]) && send(EM_EXLINEFROMCHAR, 0, offset) == 0) {
            point.y += css(12);
        }
        return {point.x, point.y};
    }

    // glyphSpan is the top and bottom of the characters [from, to) of one line in client pixels, for a markdown page whose
    // lines differ in height; false when TOM cannot tell. It is measured from the baseline by the largest character's size,
    // as the browser's mark is by each: TA_TOP and TA_BOTTOM are the line's, which hold its paragraph's space too
    bool glyphSpan(LONG from, LONG to, LONG &top, LONG &bottom) {
        if (!document) return false;
        ITextRange2 *range = nullptr;
        if (FAILED(document->Range2(from, to, &range)) || !range) return false;
        POINT base{};
        bool known = SUCCEEDED(range->GetPoint(tomStart | TA_BASELINE | TA_LEFT, &base.x, &base.y));
        float size = 0, largest = 0;
        auto mixed = [](float value) { return value == static_cast<float>(tomUndefined); };
        ITextFont *font = nullptr;
        if (SUCCEEDED(range->GetFont(&font)) && font) {
            font->GetSize(&size);
            // code beside text: a range of more than one size has none, and its font follows it
            for (LONG at = from; mixed(size) && at < to; at++) {
                float one = 0;
                if (SUCCEEDED(range->SetRange(at, at + 1)) && SUCCEEDED(font->GetSize(&one))) largest = greater(largest, one);
            }
            if (mixed(size)) size = largest;
            font->Release();
        }
        range->Release();
        if (!known || size <= 0) return false;
        ScreenToClient(window, &base);
        double em = size * 96 / 72 / kMarkdownUnit;
        top = base.y - css(em * 0.95);
        bottom = base.y + css(em * 0.27);
        return true;
    }

    LONG offsetAt(int x, int y) {
        POINTL point = {x, y};
        return static_cast<LONG>(send(EM_CHARFROMPOS, 0, reinterpret_cast<LPARAM>(&point)));
    }

    // padding and the line height follow the zoom as the page's CSS pixels do
    int css(double pixels) const { return static_cast<int>(pixels * points / 9.75 * dpi() / 96 + 0.5); }
    int padding() const { return css(16); }
    int barHeight() const { return css(35); }
    // top is where the text area starts: right under the bar, as text.css's scroller, whose 12px top padding scrolls
    // with the text (padTop)
    int top() const { return barHeight(); }

    // padTop puts text.css's 12px top padding before the first line, where it scrolls away with the text; a new
    // default paragraph format drops it, so applyFormat gives it again
    void padTop() {
        if (!document || appended == 0) return;
        HDC screen = GetDC(nullptr);
        int logical = GetDeviceCaps(screen, LOGPIXELSY);
        ReleaseDC(nullptr, screen);
        ITextRange2 *range = nullptr;
        if (FAILED(document->Range2(0, 0, &range)) || !range) return;
        ITextPara2 *para = nullptr;
        if (SUCCEEDED(range->GetPara2(&para)) && para) {
            float points = static_cast<float>(12 * 0.75 * this->points / 9.75 * dpi() / greater(logical, 1)), now = 0;
            para->GetSpaceBefore(&now);
            if (now != points) {
                // the space pushes every line down: a scrolled view (a centred --line) keeps its top line where it stood
                POINT scroll{};
                send(EM_GETSCROLLPOS, 0, reinterpret_cast<LPARAM>(&scroll));
                LONG anchor = scroll.y > 0 ? offsetAt(gutterWidth + 1, top() + 1) : -1;
                int y = anchor >= 0 ? position(anchor).y : 0;
                editable([&] { para->SetSpaceBefore(points); });
                if (anchor >= 0) scrollLineTo(anchor, y);
            }
            para->Release();
        }
        range->Release();
    }
    int lineHeight() const {
        // a markdown paragraph's line is page.css's 24px
        return greater(1, static_cast<int>(points * (markdown ? 24.0 / 13 : 20.0 / 13) * dpi() / 72 + 0.5));
    }

    // column is a markdown page's text column in `client`: page.css's 980px at most, centred, less 32px each side
    RECT column(const RECT &client) const {
        LONG room = greater<LONG>(client.right - barSize(), 0);
        LONG width = lesser<LONG>(css(980), room);
        LONG left = (room - width) / 2 + css(32);
        return {lesser(left, room), client.top, greater<LONG>(lesser(left, room), left + width - css(64)), client.bottom};
    }

    // editable lifts the page's read-only bit for the length of one change the page makes itself
    template <typename Change> void editable(Change change) {
        readOnly = false;
        text->OnTxPropertyBitsChange(TXTBIT_READONLY, 0);
        long frozen = 0;
        if (document) document->Freeze(&frozen);
        change();
        if (document) document->Unfreeze(&frozen);
        readOnly = true;
        text->OnTxPropertyBitsChange(TXTBIT_READONLY, TXTBIT_READONLY);
    }

    // chunkEnd is where a part starting at `from` ends: after a line's end, so no line is split across parts
    size_t chunkEnd(size_t from) const {
        size_t end = lesser(content.size(), from + kChunk);
        while (end < content.size() && content[end - 1] != L'\r') end++;
        return end;
    }

    void set(const uint16_t *utf16, int32_t length, bool numbered, int line, int stamp) {
        numbers.clear();
        content.assign(reinterpret_cast<const wchar_t *>(utf16), static_cast<size_t>(greater(length, 0)));
        for (size_t at = 0; at < content.size(); at++) {
            if (content[at] == L'\n') content[at] = L'\r';
        }
        lineStarts.clear();
        lineStarts.push_back(0);
        for (size_t at = 0; at + 1 < content.size(); at++) {
            if (content[at] == L'\r') lineStarts.push_back(static_cast<LONG>(at + 1));
        }
        gutter = numbered;
        targetLine = line > 0 && static_cast<size_t>(line) <= lineStarts.size() ? line : 0;
        targetShown = false;
        held = -1;
        generation = stamp;
        layoutGutter();
        appended = chunkEnd(0);
        // TxSetText reads to a terminator, which the buffer has only where a part ends
        Buffer<wchar_t> head;
        head.assign(content.data(), appended);
        head.push_back(L'\0');
        editable([&] { text->TxSetText(head.data()); });
        padTop();
        send(EM_SETSEL, 0, 0);
        currentStart = -1;
        styled = 0;
        runs.clear();
        showTarget();
        if (log && following) scrollEnd();
        InvalidateRect(window, nullptr, FALSE);
        appendNext();
    }

    // update shows a log's new text in place: what only grew is appended, anything else replaces the text
    void update(const uint16_t *utf16, int32_t length, int32_t dropped) {
        size_t size = static_cast<size_t>(greater(length, 0));
        const wchar_t *next = reinterpret_cast<const wchar_t *>(utf16);
        bool grew = appended == content.size() && size >= content.size();
        for (size_t at = 0; grew && at < content.size(); at++) {
            wchar_t unit = next[at] == L'\n' ? L'\r' : next[at];
            grew = unit == content[at];
        }
        if (!grew) {
            // a paused reader stays on its lines: the line at the top, less the lines cut from the head
            LONG topLine = -1;
            if (!following && dropped >= 0) {
                size_t line = upperBound(lineStarts, offsetAt(gutterWidth + 1, top() + 1));
                topLine = static_cast<LONG>(line > 0 ? line - 1 : 0) - dropped;
            }
            set(utf16, length, gutter, 0, generation);
            if (topLine > 0 && static_cast<size_t>(topLine) < lineStarts.size() && static_cast<size_t>(lineStarts[topLine]) < appended) {
                LONG shown = static_cast<LONG>(send(EM_EXLINEFROMCHAR, 0, lineStarts[topLine]));
                send(EM_LINESCROLL, 0, shown - static_cast<LONG>(send(EM_GETFIRSTVISIBLELINE, 0, 0)));
                InvalidateRect(window, nullptr, FALSE);
            }
            return;
        }
        size_t old = content.size();
        content.assign(next, size);
        for (size_t at = old; at < content.size(); at++) {
            if (content[at] == L'\n') content[at] = L'\r';
        }
        for (size_t at = old > 0 ? old - 1 : 0; at + 1 < content.size(); at++) {
            if (content[at] == L'\r') lineStarts.push_back(static_cast<LONG>(at + 1));
        }
        layoutGutter();
        if (appended < content.size()) appendNext();
    }

    void scrollEnd() {
        send(WM_VSCROLL, SB_BOTTOM, 0);
        InvalidateRect(window, nullptr, FALSE);
    }

    bool atBottom() {
        LONG minimum = 0, maximum = 0, position = 0, page = 0;
        BOOL enabled = FALSE;
        if (FAILED(text->TxGetVScroll(&minimum, &maximum, &position, &page, &enabled)) || !enabled) return true;
        return position + page >= maximum - lineHeight() / 2;
    }

    // scrolled tells Swift a log's view left its end, or came back to it, after a scroll the user made
    void scrolled() {
        if (markdown && text && appended > 0) {
            report(NT_TEXT_MOVED, nt_text_first_in_view(window));
        }
        if (!log) return;
        bool bottom = atBottom();
        if (bottom != following) report(NT_TEXT_SCROLLED, bottom ? 1 : 0);
    }

    void append(int stamp) {
        if (stamp != generation || appended >= content.size()) return;
        size_t end = chunkEnd(appended);
        editable([&] {
            ITextRange2 *range = nullptr;
            if (!document || FAILED(document->Range2(tomForward, tomForward, &range)) || !range) return;
            range->SetRange(tomForward, tomForward);
            BSTR part = SysAllocStringLen(content.data() + appended, static_cast<UINT>(end - appended));
            range->SetText(part);
            SysFreeString(part);
            range->Release();
        });
        appended = end;
        style(appended);
        showTarget();
        if (log && following) scrollEnd();
        InvalidateRect(window, nullptr, FALSE);
        if (appended < content.size()) appendNext();
        else report(NT_TEXT_LOADED, generation);
    }

    // showTarget puts the caret on the target line and the line in the middle of the view, once its text is in
    void showTarget() {
        if (targetLine == 0 || targetShown) return;
        LONG start = lineStarts[targetLine - 1];
        if (static_cast<size_t>(start) >= appended && appended < content.size()) return;
        targetShown = true;
        send(EM_SETSEL, start, start);
        scrollLineTo(start, centre());
        POINT now{};
        send(EM_GETSCROLLPOS, 0, reinterpret_cast<LPARAM>(&now));
        held = start;
        heldScroll = now.y;
        heldTries = 3;
        heldSize = sizeKey();
    }

    // centre is the y that puts a line in the middle of the view: text.js centres the band in the scroller's client
    // height, the bar's included, the horizontal bar's not
    int centre() {
        RECT client;
        GetClientRect(window, &client);
        return (client.bottom - (bars[1] ? barSize() : 0) - lineHeight()) / 2;
    }
    // sizeKey changes with whatever moves the centre: the view's height, the horizontal bar, the line height (DPI, zoom)
    int sizeKey() { return centre() * 4096 + lineHeight(); }

    // keepHeld puts the centred line back where showTarget put it when RichEdit's layout snapped the view to a line
    // boundary (padTop's space makes that 11 px at 100%), until the view moves by a line or more
    void keepHeld() {
        if (held < 0) return;
        POINT now{};
        send(EM_GETSCROLLPOS, 0, reinterpret_cast<LPARAM>(&now));
        int moved = now.y - heldScroll;
        // a new size, DPI or zoom moves the centre itself and gives the hold its tries again
        int size = sizeKey();
        if (size != heldSize) {
            heldSize = size;
            heldTries = 3;
        } else if (heldTries <= 0 || moved >= lineHeight() || -moved >= lineHeight()) {
            held = -1;
            return;
        }
        int wanted = centre();
        if (position(held).y == wanted) return;
        heldTries--;
        scrollLineTo(held, wanted);
        send(EM_GETSCROLLPOS, 0, reinterpret_cast<LPARAM>(&now));
        heldScroll = now.y;
    }

    // scrollLineTo scrolls the line holding `offset` to `y` in the window: a line at a time, as the scroll position
    // passes 16 bits on a long file, then the rest in pixels, which EM_LINESCROLL alone would round off
    void scrollLineTo(LONG offset, int y) {
        int height = greater(lineHeight(), 1);
        send(EM_LINESCROLL, 0, (position(offset).y - y) / height);
        int rest = position(offset).y - y;
        POINT now{};
        send(EM_GETSCROLLPOS, 0, reinterpret_cast<LPARAM>(&now));
        if (rest != 0 && now.y + rest >= 0 && now.y + rest < 0x8000) {
            now.y += rest;
            send(EM_SETSCROLLPOS, 0, reinterpret_cast<LPARAM>(&now));
        }
    }

    void paintGutter(HDC dc, const RECT &client) {
        if (lineStarts.empty() || appended == 0) return;
        LONG first = offsetAt(gutterWidth + 1, top() + 1), last = offsetAt(client.right - 1, client.bottom - 1);
        last = lesser<LONG>(last, static_cast<LONG>(appended) - 1);
        int height = lineHeight();
        size_t line = upperBound(lineStarts, first);
        line = line > 0 ? line - 1 : 0;
        if (targetLine > 0) {
            size_t index = static_cast<size_t>(targetLine - 1);
            LONG start = lineStarts[index];
            if (start <= last && (index + 1 >= lineStarts.size() || lineStarts[index + 1] > first)) {
                int top = position(start).y;
                int bottom = index + 1 < lineStarts.size() && lineStarts[index + 1] <= last ? position(lineStarts[index + 1]).y
                                                                                            : top + height;
                RECT band = {0, top, client.right, greater(bottom, top + height)};
                HBRUSH brush = CreateSolidBrush(bandColor);
                FillRect(dc, &band, brush);
                DeleteObject(brush);
            }
        }
        if (!gutter) return;
        // text.css's rule is the gutter's border, so it ends with the text and its 12px padding, not at the window's bottom
        LONG textEnd = position(static_cast<LONG>(appended) - 1).y + height + css(12);
        RECT rule = {ruleX, barHeight(), ruleX + 1, lesser<LONG>(client.bottom, greater<LONG>(textEnd, barHeight()))};
        HBRUSH brush = CreateSolidBrush(ruleColor);
        FillRect(dc, &rule, brush);
        DeleteObject(brush);
        HGDIOBJ old = SelectObject(dc, gutterFont);
        SetBkMode(dc, TRANSPARENT);
        SetTextColor(dc, gutterColor);
        for (; line < lineStarts.size() && lineStarts[line] <= last; line++) {
            int top = position(lineStarts[line]).y;
            if (top > client.bottom) break;
            if (top < this->top() - height / 2) continue;
            size_t shown = line + 1;
            if (!numbers.empty()) {
                shown = line < numbers.size() ? static_cast<size_t>(greater(numbers[line], 0)) : 0;
                if (shown == 0) continue;
            }
            wchar_t number[24];
            int digits = swprintf_s(number, L"%zu", shown);
            RECT cell = {0, top, ruleX - padding(), top + height};
            // RichEdit sets a line's glyphs on its bottom, the leading above them, so the number sits on the same bottom
            DrawTextW(dc, number, greater(digits, 0), &cell, DT_RIGHT | DT_SINGLELINE | DT_BOTTOM | DT_NOPREFIX);
        }
        SelectObject(dc, old);
    }

    // paintMatches fills the visible matches' backgrounds under the text, which RichEdit draws over a transparent page
    // markRanges finds the links and the runs MarkdownRTF marked as inline code, and takes the links' underline off:
    // page.css draws a link in its color alone
    void markRanges() {
        linkRanges.clear();
        codeRanges.clear();
        blocks.clear();
        ITextRange2 *range = nullptr;
        if (!document || FAILED(document->Range2(0, 0, &range)) || !range) return;
        LONG end = static_cast<LONG>(content.size());
        for (LONG at = 0; at < end;) {
            range->SetRange(at, at);
            long moved = 0;
            if (FAILED(range->MoveEnd(tomCharFormat, 1, &moved)) || moved == 0) break;
            long first = 0, last = 0;
            range->GetStart(&first);
            range->GetEnd(&last);
            if (last <= at) break;
            ITextFont2 *font = nullptr;
            if (SUCCEEDED(range->GetFont2(&font)) && font) {
                long kind = tomNoLink;
                float spacing = 0;
                font->GetLinkType(&kind);
                font->GetSpacing(&spacing);
                font->Release();
                bool locked = kind != tomNoLink;
                auto add = [&](Buffer<LONG> &ranges) {
                    // a link whose text changes format inside it is one link
                    if (ranges.size() >= 2 && ranges[ranges.size() - 1] == first) ranges[ranges.size() - 1] = last;
                    else { ranges.push_back(first); ranges.push_back(last); }
                };
                if (locked) add(linkRanges);
                if (spacing > 0.02f && spacing < 0.08f) add(codeRanges);
            }
            at = last;
        }
        range->Release();
        markBlocks();
        padCode();
    }

    // markBlocks finds the paragraphs page.css decorates by MarkdownRTF's mark; a quote or a code block's paragraphs that
    // follow one another are one block
    void markBlocks() {
        if (!document) return;
        // paragraphs by the text's own breaks: TOM's paragraph moves stopped at once on a page with links (md6 run)
        LONG end = static_cast<LONG>(content.size());
        for (LONG first = 0; first < end;) {
            LONG last = first;
            while (last < end && content[last] != L'\r') last++;
            if (last < end) last++;
            // MarkdownRTF's mark: the paragraph mark's spacing, 3 to 11 twips; RichEdit keeps neither outline levels nor
            // paragraph borders (md6 run)
            int kind = -1;
            ITextRange *mark = nullptr;
            if (content[last - 1] == L'\r' && SUCCEEDED(document->Range(last - 1, last, &mark)) && mark) {
                ITextFont *font = nullptr;
                float spacing = 0;
                if (SUCCEEDED(mark->GetFont(&font)) && font) {
                    font->GetSpacing(&spacing);
                    font->Release();
                }
                mark->Release();
                int twips = static_cast<int>(spacing * 20 + 0.5f);
                if (twips >= 3 && twips <= 11) kind = twips;
            }
            if (kind >= 0) {
                Decor decor = kind == 3 ? Decor::quote : kind == 4 ? Decor::line : kind == 5 ? Decor::code : Decor::heading;
                Block *previous = blocks.empty() ? nullptr : &blocks[blocks.size() - 1];
                bool joins = (decor == Decor::quote || decor == Decor::code) && previous && previous->kind == decor && previous->end == first;
                if (joins) previous->end = last;
                else blocks.push_back({first, last, decor, kind - 5});
            }
            first = last;
        }
    }

    // padCode spaces inline code from its neighbours by page.css's 0.2em padding: the character before it and its own
    // last character take the space after them, inside the tint paintCode draws
    void padCode() {
        if (codeRanges.empty() || !document) return;
        float pad = static_cast<float>(kCodePad * 72 / 96 * kMarkdownUnit);
        editable([&] {
            for (size_t index = 0; index + 1 < codeRanges.size(); index += 2) {
                LONG start = codeRanges[index], end = codeRanges[index + 1];
                LONG sides[] = {start - 1, end - 1};
                for (LONG at : sides) {
                    if (at < 0 || at >= static_cast<LONG>(content.size()) || content[at] == L'\r') continue;
                    ITextRange *one = nullptr;
                    if (SUCCEEDED(document->Range(at, at + 1, &one)) && one) {
                        ITextFont *font = nullptr;
                        if (SUCCEEDED(one->GetFont(&font)) && font) {
                            font->SetSpacing(pad);
                            font->Release();
                        }
                        one->Release();
                    }
                }
            }
        });
    }

    // pointAt is where `offset` stands in the client area, at its line's top, bottom or baseline (TA_*)
    bool pointAt(LONG offset, long align, POINT &point) {
        ITextRange *range = nullptr;
        bool known = SUCCEEDED(document->Range(offset, offset, &range)) && range &&
                     SUCCEEDED(range->GetPoint(tomStart | align | TA_LEFT, &point.x, &point.y));
        if (range) range->Release();
        if (known) ScreenToClient(window, &point);
        return known;
    }

    // spacing is the space before or after the paragraph holding `offset`, in device pixels
    int spacing(LONG offset, bool after) {
        ITextRange *range = nullptr;
        float points = 0;
        if (SUCCEEDED(document->Range(offset, offset, &range)) && range) {
            ITextPara *para = nullptr;
            if (SUCCEEDED(range->GetPara(&para)) && para) {
                if (after) para->GetSpaceAfter(&points);
                else para->GetSpaceBefore(&points);
                para->Release();
            }
            range->Release();
        }
        return css(points * 96 / 72 / kMarkdownUnit);
    }

    // paintBlocks draws the blocks' decoration under the text: a quote's 3px bar 18px left of its text, an hr's
    // hairline, a code block's tint 14px round its text and 10px above and below it
    void paintBlocks(HDC dc, const RECT &client) {
        if (!markdown || blocks.empty() || !document) return;
        LONG first = offsetAt(gutterWidth + 1, top() + 1), last = offsetAt(client.right - 1, client.bottom - 1);
        RECT text = column(client);
        RECT area = {gutterWidth, top(), client.right, client.bottom};
        draw::Painter painter(dc, area);
        for (size_t index = 0; index < blocks.size(); index++) {
            const Block &block = blocks[index];
            if (block.end < first || block.start > last + 1) continue;
            POINT head{}, foot{};
            LONG closing = greater<LONG>(block.end - 1, block.start);
            if (!pointAt(block.start, TA_TOP, head) || !pointAt(closing, TA_BOTTOM, foot)) continue;
            // a line's top is its paragraph's, above the space before: page.css starts a bar or a tint at the text
            head.y += spacing(block.start, false);
            switch (block.kind) {
            case Decor::heading:
                break;
            case Decor::quote:
                painter.fill({head.x - css(18), head.y, head.x - css(15), foot.y}, accentColor);
                break;
            case Decor::line:
                painter.fill({head.x, head.y, text.right, head.y + greater(css(1), 1)}, decorRule);
                break;
            case Decor::code:
                // the last line's bottom is below its paragraph's space after, which the tint's 10px already stand for
                painter.round({head.x - css(14), head.y - css(10), text.right, foot.y - spacing(closing, true) + css(10)},
                              static_cast<float>(css(6)), tintColor, tintColor, 0);
                break;
            }
        }
        painter.end();
    }

    // linkAt is the ordinal of the link holding `offset`, or -1
    int linkAt(LONG offset) const {
        for (size_t index = 0; index + 1 < linkRanges.size(); index += 2) {
            if (offset >= linkRanges[index] && offset < linkRanges[index + 1]) return static_cast<int>(index / 2);
        }
        return -1;
    }

    // stepLink selects the next or previous link after the caret, as Tab and Shift+Tab move through a page's links
    void stepLink(bool forward) {
        if (linkRanges.empty()) return;
        CHARRANGE selection{};
        send(EM_EXGETSEL, 0, reinterpret_cast<LPARAM>(&selection));
        size_t count = linkRanges.size() / 2, pick = forward ? 0 : count - 1;
        for (size_t step = 0; step < count; step++) {
            size_t index = forward ? step : count - 1 - step;
            if (forward ? linkRanges[index * 2] > selection.cpMin : linkRanges[index * 2] < selection.cpMin) {
                pick = index;
                break;
            }
        }
        CHARRANGE link = {linkRanges[pick * 2], linkRanges[pick * 2 + 1]};
        send(EM_EXSETSEL, 0, reinterpret_cast<LPARAM>(&link));
        send(EM_SCROLLCARET, 0, 0);
        scrolled();
        InvalidateRect(window, nullptr, FALSE);
    }

    // paintCode fills inline code's tint under its text, page.css's rounded box around the glyphs rather than the line
    void paintCode(HDC dc, const RECT &client) {
        if (!markdown || codeRanges.empty() || !document) return;
        LONG first = offsetAt(gutterWidth + 1, top() + 1), last = offsetAt(client.right - 1, client.bottom - 1);
        COLORREF tint = draw::mix(background, foreground, 0.08);
        int em = css(15 * 0.87), radius = css(4), pad = css(kCodePad);
        RECT area = {gutterWidth, top(), client.right, client.bottom};
        draw::Painter painter(dc, area);
        for (size_t index = 0; index + 1 < codeRanges.size(); index += 2) {
            LONG start = codeRanges[index], end = codeRanges[index + 1];
            if (end < first || start > last) continue;
            for (LONG from = start; from < end;) {
                LONG lineEnd = static_cast<LONG>(send(EM_LINEINDEX, send(EM_EXLINEFROMCHAR, 0, from) + 1, 0));
                LONG to = lineEnd > from && lineEnd < end ? lineEnd : end;
                ITextRange2 *range = nullptr;
                POINT base{};
                bool known = SUCCEEDED(document->Range2(from, from, &range)) && range &&
                             SUCCEEDED(range->GetPoint(tomStart | TA_BASELINE | TA_LEFT, &base.x, &base.y));
                if (range) range->Release();
                if (known) {
                    ScreenToClient(window, &base);
                    POINT a = position(from), b = position(to);
                    if (b.y != a.y) b.x = position(to - 1).x + em / 2;
                    // padCode put the padding inside: before the first character and after the last
                    painter.round({a.x - pad, base.y - em, b.x, base.y + em * 3 / 10}, static_cast<float>(radius), tint, tint, 0);
                }
                from = to;
            }
        }
        painter.end();
    }

    void paintMatches(HDC dc, const RECT &client) {
        if (matchStarts.empty()) return;
        LONG first = offsetAt(gutterWidth + 1, top() + 1), last = offsetAt(client.right - 1, client.bottom - 1);
        size_t index = lowerBound(matchStarts, first);
        if (index > 0) index--;
        int height = lineHeight();
        HRGN clip = CreateRectRgn(gutterWidth, top(), client.right, client.bottom);
        SelectClipRgn(dc, clip);
        for (; index < matchStarts.size() && matchStarts[index] <= last; index++) {
            LONG start = matchStarts[index], end = start + matchLengths[index];
            if (end < first || static_cast<size_t>(end) > appended) continue;
            HBRUSH brush = CreateSolidBrush(static_cast<int>(index) == current ? currentColor : matchColor);
            // a match across lines fills each line's part
            for (LONG from = start; from < end;) {
                LONG lineEnd = static_cast<LONG>(send(EM_LINEINDEX, send(EM_EXLINEFROMCHAR, 0, from) + 1, 0));
                LONG to = lineEnd > from && lineEnd < end ? lineEnd : end;
                POINT a = position(from), b = position(to);
                if (b.y != a.y) {
                    // the match ends this line: its end is the line's last character's right edge
                    POINT c = position(to - 1);
                    SIZE size{};
                    HDC measure = GetDC(window);
                    HGDIOBJ previous = SelectObject(measure, gutterFont);
                    GetTextExtentPoint32W(measure, L"0", 1, &size);
                    SelectObject(measure, previous);
                    ReleaseDC(window, measure);
                    b = {c.x + size.cx, a.y};
                }
                RECT fill = {a.x, a.y, greater(b.x, a.x + 1), a.y + height};
                LONG high = 0, low = 0;
                if (markdown && glyphSpan(from, to, high, low)) {
                    fill.top = high;
                    fill.bottom = low;
                }
                FillRect(dc, &fill, brush);
                from = to;
            }
            DeleteObject(brush);
        }
        SelectClipRgn(dc, nullptr);
        DeleteObject(clip);
    }

    // style applies the runs that reach into [styled, end): the text RichEdit holds that has not taken them yet
    static double now() {
        LARGE_INTEGER count, frequency;
        QueryPerformanceCounter(&count);
        QueryPerformanceFrequency(&frequency);
        return static_cast<double>(count.QuadPart) * 1000.0 / static_cast<double>(frequency.QuadPart);
    }

    // paintRuns colors [from, end) by the runs and returns where it stopped: `end`, or earlier once `deadline` (ms on
    // now()'s clock, 0 for none) passes, so no slice of a long file holds the UI thread
    size_t paintRuns(size_t from, size_t end, double deadline) {
        if (!document || runs.empty() || end <= from) return end;
        size_t low = 0, high = runs.size();
        while (low < high) {
            size_t mid = (low + high) / 2;
            if (static_cast<size_t>(runs[mid].start + runs[mid].length) <= from) low = mid + 1; else high = mid;
        }
        ITextRange2 *range = nullptr;
        if (FAILED(document->Range2(0, 0, &range)) || !range) return end;
        // a range's font follows the range, so one object serves every run: a font per run cost most of the time
        ITextFont2 *font = nullptr;
        if (FAILED(range->GetFont2(&font)) || !font) {
            range->Release();
            return end;
        }
        size_t reached = end;
        editable([&] {
            for (size_t at = low; at < runs.size() && static_cast<size_t>(runs[at].start) < end; at++) {
                if (deadline > 0 && (at - low) % 8 == 7 && now() > deadline) {
                    reached = greater<size_t>(from, static_cast<size_t>(runs[at].start));
                    break;
                }
                const Run &run = runs[at];
                LONG start = greater<LONG>(run.start, static_cast<LONG>(from));
                LONG stop = lesser<LONG>(run.start + run.length, static_cast<LONG>(end));
                if (stop <= start) continue;
                range->SetRange(start, stop);
                if (run.foreground != kNoColor) font->SetForeColor(static_cast<long>(colorref(run.foreground)));
                if (run.background != kNoColor) font->SetBackColor(static_cast<long>(colorref(run.background)));
                if (run.flags & 1) font->SetBold(tomTrue);
                if (run.flags & 2) font->SetItalic(tomTrue);
            }
        });
        font->Release();
        range->Release();
        return reached;
    }

    // style colors the text up to `end` behind `styled`, a slice at a time: what is left goes on in kStyle messages
    void style(size_t end) {
        if (!document || runs.empty() || end <= styled) {
            styled = greater(styled, end);
            return;
        }
        styled = paintRuns(styled, end, now() + kSlice);
        if (styled < appended && !stylePosted) {
            stylePosted = true;
            styleNext();
        }
    }

    // styleNext and appendNext ask for the next slice: at once, or after the input that waits
    void styleNext() {
        if (HIWORD(GetQueueStatus(QS_INPUT))) SetTimer(window, kStyleTimer, USER_TIMER_MINIMUM, nullptr);
        else PostMessageW(window, kStyle, 0, 0);
    }
    void appendNext() {
        if (HIWORD(GetQueueStatus(QS_INPUT))) SetTimer(window, kAppendTimer, USER_TIMER_MINIMUM, nullptr);
        else PostMessageW(window, kAppend, static_cast<WPARAM>(generation), 0);
    }

    // styleView colors the screen in view where the slices have not reached yet
    void styleView() {
        viewPosted = false;
        RECT client;
        GetClientRect(window, &client);
        LONG first = offsetAt(gutterWidth + 1, top() + 1), last = offsetAt(client.right - 1, client.bottom - 1);
        if (last + 1 > static_cast<LONG>(styled) && last > first) {
            paintRuns(greater(static_cast<size_t>(first), styled), lesser<size_t>(static_cast<size_t>(last) + 1, appended), 0);
        }
    }

    // styleMore is one kStyle slice; the last reports how long the whole pass took, NT_TEXT_STYLED
    void styleMore() {
        stylePosted = false;
        if (runs.empty()) return;
        style(appended);
        if (styled >= appended && styleStarted > 0) {
            report(NT_TEXT_STYLED, static_cast<int32_t>(now() - styleStarted));
            styleStarted = 0;
        }
    }

    // unstyle gives [start, stop) the page's own look, before runs are applied again
    void unstyle(LONG start, LONG stop) {
        if (!document || stop <= start) return;
        ITextRange2 *range = nullptr;
        if (FAILED(document->Range2(start, stop, &range)) || !range) return;
        ITextFont2 *font = nullptr;
        if (SUCCEEDED(range->GetFont2(&font)) && font) {
            editable([&] {
                font->SetForeColor(static_cast<long>(foreground));
                font->SetBackColor(tomAutoColor);
                font->SetBold(tomFalse);
                font->SetItalic(tomFalse);
            });
            font->Release();
        }
        range->Release();
    }

    // recolor gives range [start, start+length) `color`, the current match's text color or the page's own
    void recolor(LONG start, LONG length, COLORREF color) {
        if (!document || length <= 0 || static_cast<size_t>(start + length) > appended) return;
        ITextRange2 *range = nullptr;
        if (FAILED(document->Range2(start, start + length, &range)) || !range) return;
        ITextFont2 *font = nullptr;
        if (SUCCEEDED(range->GetFont2(&font)) && font) {
            editable([&] { font->SetForeColor(static_cast<long>(color)); });
            font->Release();
        }
        range->Release();
    }

    void showCurrent() {
        if (markdown) return showCurrentMarkdown();
        if (currentStart >= 0) {
            unstyle(currentStart, currentStart + currentLength);
            size_t was = styled;
            styled = static_cast<size_t>(currentStart);
            style(static_cast<size_t>(currentStart + currentLength));
            styled = greater(was, styled);
        }
        currentStart = -1;
        if (current < 0 || static_cast<size_t>(current) >= matchStarts.size()) return;
        currentStart = matchStarts[current];
        currentLength = matchLengths[current];
        recolor(currentStart, currentLength, currentText);
    }

    // showCurrentMarkdown gives the current match its text color, and its old match back the colors the RTF gave it
    void showCurrentMarkdown() {
        if (currentStart >= 0 && document) {
            editable([&] {
                for (size_t at = 0; at < savedColors.size(); at++) {
                    ITextRange2 *range = nullptr;
                    if (FAILED(document->Range2(currentStart + static_cast<LONG>(at), currentStart + static_cast<LONG>(at) + 1, &range)) || !range) continue;
                    ITextFont2 *font = nullptr;
                    if (SUCCEEDED(range->GetFont2(&font)) && font) {
                        font->SetForeColor(savedColors[at]);
                        font->Release();
                    }
                    range->Release();
                }
            });
        }
        currentStart = -1;
        savedColors.clear();
        if (current < 0 || static_cast<size_t>(current) >= matchStarts.size() || !document) return;
        currentStart = matchStarts[current];
        currentLength = matchLengths[current];
        for (LONG at = 0; at < currentLength; at++) {
            long color = static_cast<long>(foreground);
            ITextRange2 *range = nullptr;
            if (SUCCEEDED(document->Range2(currentStart + at, currentStart + at + 1, &range)) && range) {
                ITextFont2 *font = nullptr;
                if (SUCCEEDED(range->GetFont2(&font)) && font) {
                    font->GetForeColor(&color);
                    font->Release();
                }
                range->Release();
            }
            savedColors.push_back(color);
        }
        recolor(currentStart, currentLength, currentText);
    }

    // setMarkdown shows a markdown page's RTF; its pictures follow in nt_text_image
    void setMarkdown(const uint16_t *utf16, int32_t length, int stamp) {
        markdown = true;
        gutter = false;
        numbers.clear();
        wrap = true;
        text->OnTxPropertyBitsChange(TXTBIT_WORDWRAP, TXTBIT_WORDWRAP);
        targetLine = 0;
        generation = stamp;
        currentStart = -1;
        savedColors.clear();
        runs.clear();
        styled = 0;
        layoutBar();
        applyFormat();
        BSTR rtf = SysAllocStringLen(reinterpret_cast<const wchar_t *>(utf16), static_cast<UINT>(greater(length, 0)));
        editable([&] {
            ITextRange2 *range = nullptr;
            if (!document || FAILED(document->Range2(0, tomForward, &range)) || !range) return;
            range->SetText2(tomConvertRTF, rtf);
            range->Release();
        });
        SysFreeString(rtf);
        // what Swift searches and the page marks: the document's own text, tables' and pictures' marks included
        content.clear();
        ITextRange2 *all = nullptr;
        if (document && SUCCEEDED(document->Range2(0, tomForward, &all)) && all) {
            BSTR whole = nullptr;
            if (SUCCEEDED(all->GetText(&whole)) && whole) {
                content.assign(whole, SysStringLen(whole));
                SysFreeString(whole);
            }
            all->Release();
        }
        appended = content.size();
        lineStarts.clear();
        lineStarts.push_back(0);
        send(EM_SETEVENTMASK, 0, ENM_LINK);
        // the one-cell rows that draw a heading's or quote's rule would otherwise show RichEdit's gridlines on every side
        send(EM_SETEDITSTYLE, SES_HIDEGRIDLINES, SES_HIDEGRIDLINES);
        markRanges();
        send(EM_SETSEL, 0, 0);
        send(WM_VSCROLL, SB_TOP, 0);
        InvalidateRect(window, nullptr, FALSE);
        report(NT_TEXT_LOADED, generation);
    }

    // image puts picture `ordinal` (the ordinal-th U+E000) in, decoded by WIC: turned as its EXIF says, a GIF's first
    // frame, at most `widest` CSS pixels wide
    bool image(int ordinal, const uint8_t *bytes, int32_t length, double widest, const wchar_t *alt);

    void reveal(LONG start, LONG length) {
        RECT client;
        GetClientRect(window, &client);
        LONG first = offsetAt(gutterWidth + 1, top() + 1), last = offsetAt(client.right - 1, client.bottom - lineHeight());
        if (start >= first && start + length <= last) return;
        LONG shownFirst = static_cast<LONG>(send(EM_GETFIRSTVISIBLELINE, 0, 0));
        LONG line = static_cast<LONG>(send(EM_EXLINEFROMCHAR, 0, start));
        LONG rows = (client.bottom - top()) / lineHeight();
        send(EM_LINESCROLL, 0, line - shownFirst - rows / 2);
        // a long line's match may sit past the right edge
        POINT at = position(start);
        if (!wrap && (at.x < gutterWidth || at.x > client.right - padding())) {
            send(EM_SETSEL, start, start + length);
            send(EM_SCROLLCARET, 0, 0);
        }
        InvalidateRect(window, nullptr, FALSE);
    }

    void setWrap(bool on) {
        if (on == wrap) return;
        LONG topOffset = offsetAt(gutterWidth + 1, top() + 1);
        size_t line = upperBound(lineStarts, topOffset);
        LONG keep = line > 0 ? lineStarts[line - 1] : 0;
        wrap = on;
        text->OnTxPropertyBitsChange(TXTBIT_WORDWRAP, on ? TXTBIT_WORDWRAP : 0);
        LONG shownFirst = static_cast<LONG>(send(EM_GETFIRSTVISIBLELINE, 0, 0));
        send(EM_LINESCROLL, 0, static_cast<LONG>(send(EM_EXLINEFROMCHAR, 0, keep)) - shownFirst);
        InvalidateRect(window, nullptr, FALSE);
    }

    // paintHeader draws the pinned row: text.css's 6px padding around it, its number, bold text moved sideways with the
    // columns, and a rule under it
    void paintHeader(HDC dc, const RECT &client) {
        if (!header || lineStarts.size() < 2 || static_cast<size_t>(lineStarts[1]) > appended) return;
        LONG minimum = 0, maximum = 0, position = 0, page = 0;
        BOOL enabled = FALSE;
        if (FAILED(text->TxGetVScroll(&minimum, &maximum, &position, &page, &enabled)) || position <= css(6)) return;
        LONG across = 0;
        text->TxGetHScroll(&minimum, &maximum, &across, &page, &enabled);
        int height = lineHeight(), top = barHeight();
        RECT strip = {0, top, client.right, top + css(6) + height + css(6) + 1};
        HBRUSH brush = CreateSolidBrush(background);
        FillRect(dc, &strip, brush);
        DeleteObject(brush);
        RECT rule = {0, strip.bottom - 1, client.right, strip.bottom};
        brush = CreateSolidBrush(ruleColor);
        FillRect(dc, &rule, brush);
        if (gutter) {
            RECT edge = {ruleX, top, ruleX + 1, strip.bottom};
            FillRect(dc, &edge, brush);
        }
        DeleteObject(brush);
        SetBkMode(dc, TRANSPARENT);
        RECT cell = {0, top + css(6), ruleX - padding(), top + css(6) + height};
        if (gutter) draw::label(dc, gutterFont, gutterColor, L"1", cell, DT_RIGHT | DT_SINGLELINE | DT_BOTTOM | DT_NOPREFIX);
        HRGN clip = CreateRectRgn(gutterWidth, top, client.right, strip.bottom - 1);
        SelectClipRgn(dc, clip);
        HGDIOBJ old = SelectObject(dc, headerFont);
        SetTextColor(dc, foreground);
        RECT row = {gutterWidth - across, top + css(6), client.right, top + css(6) + height};
        DrawTextW(dc, content.data(), static_cast<int>(lineStarts[1] - 1), &row, DT_LEFT | DT_SINGLELINE | DT_BOTTOM | DT_NOPREFIX | DT_EXPANDTABS);
        SelectObject(dc, old);
        SelectClipRgn(dc, nullptr);
        DeleteObject(clip);
    }

    // text.css has no scroll bar style, so the page's bars are Chromium's dark ones: a 15px track, a rounded thumb
    int barSize() const { return css(15); }

    RECT track(int bar) {
        RECT client;
        GetClientRect(window, &client);
        if (bar == 0) return {client.right - barSize(), barHeight(), client.right, client.bottom - (bars[1] ? barSize() : 0)};
        return {gutterWidth, client.bottom - barSize(), client.right - (bars[0] ? barSize() : 0), client.bottom};
    }

    // scroll reads RichEdit's range for a bar: false when there is nothing to scroll
    bool scroll(int bar, LONG &minimum, LONG &maximum, LONG &position, LONG &page) {
        BOOL enabled = FALSE;
        minimum = maximum = position = page = 0;
        HRESULT read = bar == 0 ? text->TxGetVScroll(&minimum, &maximum, &position, &page, &enabled)
                                : text->TxGetHScroll(&minimum, &maximum, &position, &page, &enabled);
        return SUCCEEDED(read) && bars[bar] && maximum - minimum > page && page > 0;
    }

    RECT thumb(int bar) {
        LONG minimum, maximum, position, page;
        if (!text || !scroll(bar, minimum, maximum, position, page)) return {};
        RECT along = track(bar);
        int length = bar == 0 ? along.bottom - along.top : along.right - along.left;
        int size = greater(css(20), static_cast<int>(static_cast<double>(length) * page / (maximum - minimum)));
        size = lesser(size, length);
        int at = static_cast<int>(static_cast<double>(length - size) * (position - minimum) / greater<LONG>(maximum - minimum - page, 1));
        int inset = css(3);
        if (bar == 0) return {along.left + inset, along.top + at + inset, along.right - inset, along.top + at + size - inset};
        return {along.left + at + inset, along.top + inset, along.left + at + size - inset, along.bottom - inset};
    }

    int barAt(int x, int y) {
        POINT point = {x, y};
        for (int bar = 0; bar < 2; bar++) {
            RECT along = track(bar);
            if (bars[bar] && PtInRect(&along, point)) return bar;
        }
        return -1;
    }

    void paintBars(HDC dc) {
        for (int bar = 0; bar < 2; bar++) {
            RECT shown = thumb(bar);
            if (IsRectEmpty(&shown)) continue;
            RECT along = track(bar);
            draw::Painter painter(dc, along);
            float radius = static_cast<float>(bar == 0 ? shown.right - shown.left : shown.bottom - shown.top) / 2;
            COLORREF fill = draw::mix(background, foreground, grabbed == bar ? 0.6 : hotBar == bar ? 0.5 : 0.35);
            painter.round(shown, radius, fill, fill, 0);
        }
    }

    // press takes a press on a bar: the thumb is held for a drag, the track either side pages toward the pointer
    void pressBar(int bar, int x, int y) {
        RECT held = thumb(bar);
        if (IsRectEmpty(&held)) return;
        int at = bar == 0 ? y : x, from = bar == 0 ? held.top : held.left, to = bar == 0 ? held.bottom : held.right;
        if (at >= from && at < to) {
            grabbed = bar;
            grip = at - from;
            SetCapture(window);
        } else {
            send(bar == 0 ? WM_VSCROLL : WM_HSCROLL, at < from ? SB_PAGEUP : SB_PAGEDOWN, 0);
            scrolled();
        }
        InvalidateRect(window, nullptr, FALSE);
    }

    // drag moves the held thumb under the pointer: by display lines down the page, whose pixel range passes 16 bits on
    // a long text, and by pixels across it
    void drag(int x, int y) {
        LONG minimum, maximum, position, page;
        if (grabbed < 0 || !scroll(grabbed, minimum, maximum, position, page)) return;
        RECT along = track(grabbed), held = thumb(grabbed);
        int length = grabbed == 0 ? along.bottom - along.top : along.right - along.left;
        int size = grabbed == 0 ? held.bottom - held.top + 2 * css(3) : held.right - held.left + 2 * css(3);
        int at = (grabbed == 0 ? y - along.top : x - along.left) - grip;
        double share = static_cast<double>(lesser(greater(at, 0), greater(length - size, 1))) / greater(length - size, 1);
        if (grabbed == 0) {
            LONG lines = static_cast<LONG>(send(EM_GETLINECOUNT, 0, 0));
            LONG rows = greater<LONG>(1, page / greater(lineHeight(), 1));
            LONG wanted = static_cast<LONG>(share * greater<LONG>(lines - rows, 0) + 0.5);
            send(EM_LINESCROLL, 0, wanted - static_cast<LONG>(send(EM_GETFIRSTVISIBLELINE, 0, 0)));
        } else {
            POINT now{};
            send(EM_GETSCROLLPOS, 0, reinterpret_cast<LPARAM>(&now));
            now.x = static_cast<LONG>(share * (maximum - minimum - page)) + minimum;
            send(EM_SETSCROLLPOS, 0, reinterpret_cast<LPARAM>(&now));
        }
        InvalidateRect(window, nullptr, FALSE);
    }

    void release() {
        if (grabbed < 0) return;
        grabbed = -1;
        if (GetCapture() == window) ReleaseCapture();
        scrolled();
        InvalidateRect(window, nullptr, FALSE);
    }

    void paint(HDC target) {
        RECT client;
        GetClientRect(window, &client);
        if (client.right <= 0 || client.bottom <= 0) return;
        keepHeld();
        HDC memory = CreateCompatibleDC(target);
        HBITMAP bitmap = CreateCompatibleBitmap(target, client.right, client.bottom);
        HGDIOBJ old = SelectObject(memory, bitmap);
        HBRUSH brush = CreateSolidBrush(background);
        FillRect(memory, &client, brush);
        DeleteObject(brush);
        if (text) {
            if (!markdown) paintGutter(memory, client);
            paintBlocks(memory, client);
            paintCode(memory, client);
            paintMatches(memory, client);
        }
        RECT area = client;
        area.left = gutterWidth;
        if (markdown) area.right = column(client).right;
        area.top = lesser<LONG>(top(), area.bottom);
        if (text && area.right > area.left) {
            RECTL bounds = {area.left, area.top, area.right, area.bottom};
            text->TxDraw(DVASPECT_CONTENT, 0, nullptr, nullptr, memory, nullptr, &bounds, nullptr, &area, nullptr, 0,
                         TXTVIEW_ACTIVE);
        }
        if (text) paintHeader(memory, client);
        if (text) paintBars(memory);
        if (appended > 0 && painted != generation) {
            painted = generation;
            report(NT_TEXT_PAINTED, generation);
        }
        paintBar(memory, client);
        BitBlt(target, 0, 0, client.right, client.bottom, memory, 0, 0, SRCCOPY);
        SelectObject(memory, old);
        DeleteObject(bitmap);
        DeleteDC(memory);
    }

    // a key the page does not read itself goes to the shell, as a WebView2 page's PageEscapeKeys and PageShortcutKeys do
    bool key(WPARAM key) {
        int32_t held = modifiers();
        bool control = held == 2;
        if (markdown && !linkRanges.empty() && key == VK_TAB && (held == 0 || held == 1)) return stepLink(held == 0), true;
        if (markdown && key == VK_RETURN && held == 0) {
            CHARRANGE selection{};
            send(EM_EXGETSEL, 0, reinterpret_cast<LPARAM>(&selection));
            if (int link = linkAt(selection.cpMin); link >= 0) return report(NT_TEXT_LINK, link), true;
        }
        if (key == VK_ESCAPE && held == 0) return report(NT_TEXT_ESCAPE), true;
        if (log && held == 0 && (key == VK_HOME || key == VK_END)) return report(NT_TEXT_CHAR, key == VK_HOME ? 'g' : 'G'), true;
        if (control && key == VK_OEM_PERIOD) return report(NT_TEXT_ESCAPE), true;
        if (control && key == 'F') return report(NT_TEXT_FIND), true;
        if ((key == VK_F5 && held == 0) || (control && key == 'R')) return report(NT_TEXT_RELOAD), true;
        // b is how long the key waited in the queue, which a slice the page posted itself must not stretch
        int32_t waited = static_cast<int32_t>(GetTickCount() - static_cast<DWORD>(GetMessageTime()));
        if (control && (key == VK_OEM_PLUS || key == VK_ADD)) return report(NT_TEXT_ZOOM, 1, waited), true;
        if (control && (key == VK_OEM_MINUS || key == VK_SUBTRACT)) return report(NT_TEXT_ZOOM, -1, waited), true;
        if (control && (key == '0' || key == VK_NUMPAD0)) return report(NT_TEXT_ZOOM, 0, waited), true;
        // copying and selecting all stay the page's own
        if (control && (key == 'C' || key == 'A' || key == VK_INSERT || key == VK_HOME || key == VK_END)) return false;
        if (key == VK_SHIFT || key == VK_CONTROL || key == VK_MENU) return false;
        if (held & 6) return report(NT_TEXT_KEY, static_cast<int32_t>(key), held), true;
        return false;
    }

    // ITextHost2
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **out) override {
        const Services &s = services();
        if (riid == IID_IUnknown || riid == *s.textHost || (s.textHost2 && riid == *s.textHost2)) {
            *out = static_cast<ITextHost2 *>(this);
            return S_OK;
        }
        *out = nullptr;
        return E_NOINTERFACE;
    }
    // the page owns its host's lifetime; RichEdit's references never free it
    ULONG STDMETHODCALLTYPE AddRef() override { return 1; }
    ULONG STDMETHODCALLTYPE Release() override { return 1; }
    // what RichEdit draws outside a paint (an object, a link under the mouse) stays out of the bar it does not know about
    HDC TxGetDC() override {
        HDC dc = GetDC(window);
        RECT client;
        if (dc && GetClientRect(window, &client)) IntersectClipRect(dc, 0, top(), client.right, client.bottom);
        return dc;
    }
    INT TxReleaseDC(HDC dc) override { return ReleaseDC(window, dc); }
    // the page draws its own scroll bars (bars below): RichEdit says when each is needed, and its range is read back
    BOOL TxShowScrollBar(INT bar, BOOL show) override {
        bool was[2] = {bars[0], bars[1]};
        if (bar == SB_VERT || bar == SB_BOTH) bars[0] = show != FALSE;
        if (bar == SB_HORZ || bar == SB_BOTH) bars[1] = show != FALSE;
        if (was[0] != bars[0] || was[1] != bars[1]) PostMessageW(window, kBars, 0, 0);
        return TRUE;
    }
    BOOL TxEnableScrollBar(INT, INT) override { return TRUE; }
    BOOL TxSetScrollRange(INT, LONG, INT, BOOL) override { return TRUE; }
    BOOL TxSetScrollPos(INT, INT, BOOL) override {
        // a scroll past what the slices have colored colors the new screen at once, as the first screen was
        if (!runs.empty() && styled < appended && !viewPosted) {
            viewPosted = true;
            PostMessageW(window, kStyleView, 0, 0);
        }
        InvalidateRect(window, nullptr, FALSE);
        return TRUE;
    }
    void TxInvalidateRect(LPCRECT, BOOL) override { InvalidateRect(window, nullptr, FALSE); }
    void TxViewChange(BOOL update) override {
        if (update) UpdateWindow(window);
    }
    // a read-only page has no caret, as text.js's has none: none is created, so RichEdit cannot show one after a
    // Wrap or a selection; readers follow the selection through the TextPattern
    BOOL TxCreateCaret(HBITMAP, INT, INT) override { return TRUE; }
    // a read-only page keeps its caret for keyboard selection and UI Automation but never draws it, as WebView2's
    BOOL TxShowCaret(BOOL) override { return TRUE; }
    BOOL TxSetCaretPos(INT, INT) override { return TRUE; }
    BOOL TxSetTimer(UINT id, UINT ms) override { return SetTimer(window, id, ms, nullptr) != 0; }
    void TxKillTimer(UINT id) override { KillTimer(window, id); }
    void TxScrollWindowEx(INT, INT, LPCRECT, LPCRECT, HRGN, LPRECT, UINT) override { InvalidateRect(window, nullptr, FALSE); }
    void TxSetCapture(BOOL capture) override {
        if (capture) SetCapture(window);
        else ReleaseCapture();
    }
    void TxSetFocus() override { SetFocus(window); }
    void TxSetCursor(HCURSOR cursor, BOOL) override { SetCursor(cursor); }
    BOOL TxScreenToClient(LPPOINT point) override { return ScreenToClient(window, point); }
    BOOL TxClientToScreen(LPPOINT point) override { return ClientToScreen(window, point); }
    HRESULT TxActivate(LONG *old) override {
        *old = 0;
        return S_OK;
    }
    HRESULT TxDeactivate(LONG) override { return S_OK; }
    HRESULT TxGetClientRect(LPRECT rect) override {
        GetClientRect(window, rect);
        // the vertical bar always has its room, so wrapped text never runs under it and appearing does not rewrap
        rect->right = greater<LONG>(rect->left, rect->right - barSize());
        if (bars[1]) rect->bottom = greater<LONG>(rect->top, rect->bottom - barSize());
        if (markdown) {
            RECT client;
            GetClientRect(window, &client);
            RECT area = column(client);
            rect->left = area.left;
            rect->right = greater<LONG>(area.left, lesser<LONG>(area.right, rect->right));
        } else {
            rect->left = lesser<LONG>(rect->left + gutterWidth, rect->right);
        }
        rect->top = lesser<LONG>(rect->top + top(), rect->bottom);
        return S_OK;
    }
    HRESULT TxGetViewInset(LPRECT rect) override {
        SetRectEmpty(rect);
        return S_OK;
    }
    HRESULT TxGetCharFormat(const CHARFORMATW **format) override {
        *format = &charFormat;
        return S_OK;
    }
    HRESULT TxGetParaFormat(const PARAFORMAT **format) override {
        *format = reinterpret_cast<const PARAFORMAT *>(&paraFormat);
        return S_OK;
    }
    COLORREF TxGetSysColor(int index) override {
        if (index == COLOR_WINDOW) return background;
        if (index == COLOR_WINDOWTEXT) return foreground;
        return GetSysColor(index);
    }
    HRESULT TxGetBackStyle(TXTBACKSTYLE *style) override {
        *style = TXTBACK_TRANSPARENT;
        return S_OK;
    }
    HRESULT TxGetMaxLength(DWORD *length) override {
        *length = 0x7ffffff0;
        return S_OK;
    }
    HRESULT TxGetScrollBars(DWORD *bars) override {
        *bars = WS_VSCROLL | WS_HSCROLL | ES_AUTOVSCROLL | ES_AUTOHSCROLL;
        return S_OK;
    }
    HRESULT TxGetPasswordChar(TCHAR *) override { return S_FALSE; }
    HRESULT TxGetAcceleratorPos(LONG *position) override {
        *position = -1;
        return S_OK;
    }
    HRESULT TxGetExtent(LPSIZEL) override { return E_NOTIMPL; }
    HRESULT OnTxCharFormatChange(const CHARFORMATW *) override { return S_OK; }
    HRESULT OnTxParaFormatChange(const PARAFORMAT *) override { return S_OK; }
    HRESULT TxGetPropertyBits(DWORD mask, DWORD *bits) override {
        DWORD all = TXTBIT_MULTILINE | TXTBIT_RICHTEXT | (readOnly ? TXTBIT_READONLY : 0) | (wrap ? TXTBIT_WORDWRAP : 0);
        *bits = all & mask;
        return S_OK;
    }
    HRESULT TxNotify(DWORD code, void *data) override {
        // a markdown link: a click, or UI Automation's Invoke; the mouse's other messages only pass over it
        if (code == EN_LINK && markdown && data) {
            const ENLINK *link = static_cast<const ENLINK *>(data);
            UINT message = link->msg;
            if (message != WM_MOUSEMOVE && message != WM_SETCURSOR && message != WM_LBUTTONDOWN && message != WM_LBUTTONDBLCLK &&
                message != WM_RBUTTONDOWN && message != WM_RBUTTONUP && message != WM_MBUTTONDOWN && message != WM_MBUTTONUP) {
                // the range starts at the field's hidden instruction: the link is the one the range reaches into
                int ordinal = linkAt(greater<LONG>(link->chrg.cpMax - 1, link->chrg.cpMin));
                // a press that dragged selected text instead; UI Automation's Invoke comes with no press
                bool dragged = message == WM_LBUTTONUP && pressedAt.x >= 0 &&
                               (abs(link->lParam ? GET_X_LPARAM_(link->lParam) - pressedAt.x : 0) > GetSystemMetrics(SM_CXDRAG) ||
                                abs(link->lParam ? GET_Y_LPARAM_(link->lParam) - pressedAt.y : 0) > GetSystemMetrics(SM_CYDRAG));
                pressedAt = {-1, -1};
                if (ordinal >= 0 && !dragged) report(NT_TEXT_LINK, ordinal);
            }
        }
        return S_OK;
    }
    HIMC TxImmGetContext() override { return nullptr; }
    void TxImmReleaseContext(HIMC) override {}
    HRESULT TxGetSelectionBarWidth(LONG *width) override {
        *width = 0;
        return S_OK;
    }
    BOOL TxIsDoubleClickPending() override {
        MSG message;
        return PeekMessageW(&message, window, WM_LBUTTONDBLCLK, WM_LBUTTONDBLCLK, PM_NOREMOVE);
    }
    HRESULT TxGetWindow(HWND *out) override {
        *out = window;
        return S_OK;
    }
    HRESULT TxSetForegroundWindow() override { return S_OK; }
    HPALETTE TxGetPalette() override { return nullptr; }
    HRESULT TxGetEastAsianFlags(LONG *flags) override {
        *flags = 0;
        return S_OK;
    }
    HCURSOR TxSetCursor2(HCURSOR cursor, BOOL) override { return SetCursor(cursor); }
    void TxFreeTextServicesNotification() override {}
    HRESULT TxGetEditStyle(DWORD, DWORD *style) override {
        *style = 0;
        return S_OK;
    }
    HRESULT TxGetWindowStyles(DWORD *style, DWORD *extended) override {
        *style = static_cast<DWORD>(GetWindowLongW(window, GWL_STYLE));
        *extended = static_cast<DWORD>(GetWindowLongW(window, GWL_EXSTYLE));
        return S_OK;
    }
    HRESULT TxShowDropCaret(BOOL, HDC, LPCRECT) override { return S_OK; }
    // DestroyCaret would take the thread's caret, which may be the Find field's
    HRESULT TxDestroyCaret() override { return S_OK; }
    HRESULT TxGetHorzExtent(LONG *extent) override {
        *extent = 0;
        return S_OK;
    }
};


// Access is the page in UI Automation (#834): a pane named "Text page: <file>" whose one child is the document RichEdit
// provides for a windowless host, with its text, lines, selection and visible ranges. UI Automation may call it off the
// UI thread, so it keeps its own copy of what it answers and never reaches into the page.
class Access final : public IRawElementProviderSimple,
                     public IRawElementProviderFragment,
                     public IRawElementProviderFragmentRoot,
                     public IRawElementProviderWindowlessSite,
                     public IRichEditUiaInformation,
                     public IRicheditUiaOverrides {
public:
    explicit Access(HWND window) : window(window) { InitializeCriticalSection(&lock); }
    ~Access() {
        if (document) document->Release();
        if (provider) provider->Release();
        DeleteCriticalSection(&lock);
    }

    // attach asks RichEdit for its document provider, with this object as its site
    void attach(ITextServices *text) {
        IRicheditWindowlessAccessibility *accessibility = nullptr;
        if (FAILED(text->QueryInterface(__uuidof(IRicheditWindowlessAccessibility), reinterpret_cast<void **>(&accessibility))) ||
            !accessibility) {
            return;
        }
        accessibility->CreateProvider(static_cast<IRawElementProviderWindowlessSite *>(this), &provider);
        accessibility->Release();
        if (provider) provider->QueryInterface(__uuidof(IRawElementProviderFragment), reinterpret_cast<void **>(&document));
    }

    void name(const wchar_t *file) {
        EnterCriticalSection(&lock);
        swprintf_s(title, L"Text page: %ls", file ? file : L"");
        LeaveCriticalSection(&lock);
    }

    // text is the document area in screen coordinates, `inset` from the window's left and top
    void place(int left, int top) {
        EnterCriticalSection(&lock);
        insetLeft = left;
        insetTop = top;
        LeaveCriticalSection(&lock);
    }

    void detach() {
        UiaDisconnectProvider(static_cast<IRawElementProviderSimple *>(this));
        EnterCriticalSection(&lock);
        window = nullptr;
        IRawElementProviderFragment *gone = document;
        document = nullptr;
        LeaveCriticalSection(&lock);
        if (gone) gone->Release();
    }

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID id, void **out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        if (id == __uuidof(IUnknown) || id == __uuidof(IRawElementProviderSimple)) *out = static_cast<IRawElementProviderSimple *>(this);
        else if (id == __uuidof(IRawElementProviderFragment)) *out = static_cast<IRawElementProviderFragment *>(this);
        else if (id == __uuidof(IRawElementProviderFragmentRoot)) *out = static_cast<IRawElementProviderFragmentRoot *>(this);
        else if (id == __uuidof(IRawElementProviderWindowlessSite)) *out = static_cast<IRawElementProviderWindowlessSite *>(this);
        else if (id == __uuidof(IRichEditUiaInformation)) *out = static_cast<IRichEditUiaInformation *>(this);
        else if (services().uiaOverrides && id == *services().uiaOverrides) *out = static_cast<IRicheditUiaOverrides *>(this);
        else return E_NOINTERFACE;
        AddRef();
        return S_OK;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return static_cast<ULONG>(InterlockedIncrement(&references)); }
    ULONG STDMETHODCALLTYPE Release() override {
        LONG left = InterlockedDecrement(&references);
        if (left == 0) delete this;
        return static_cast<ULONG>(left);
    }

    // IRawElementProviderSimple
    HRESULT STDMETHODCALLTYPE get_ProviderOptions(ProviderOptions *options) override {
        *options = static_cast<ProviderOptions>(ProviderOptions_ServerSideProvider | ProviderOptions_UseComThreading);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetPatternProvider(PATTERNID, IUnknown **out) override {
        *out = nullptr;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetPropertyValue(PROPERTYID id, VARIANT *value) override {
        VariantInit(value);
        if (id == UIA_NamePropertyId) {
            value->vt = VT_BSTR;
            value->bstrVal = named();
        } else if (id == UIA_ControlTypePropertyId) {
            value->vt = VT_I4;
            value->lVal = UIA_PaneControlTypeId;
        }
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_HostRawElementProvider(IRawElementProviderSimple **out) override {
        *out = nullptr;
        HWND host = shown();
        return host ? UiaHostProviderFromHwnd(host, out) : UIA_E_ELEMENTNOTAVAILABLE;
    }

    // IRawElementProviderFragment: the pane, parent of the document
    HRESULT STDMETHODCALLTYPE Navigate(NavigateDirection direction, IRawElementProviderFragment **out) override {
        *out = nullptr;
        if (direction == NavigateDirection_FirstChild || direction == NavigateDirection_LastChild) *out = child();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetRuntimeId(SAFEARRAY **out) override {
        *out = nullptr;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE get_BoundingRectangle(UiaRect *rect) override {
        rect->left = rect->top = rect->width = rect->height = 0;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetEmbeddedFragmentRoots(SAFEARRAY **out) override {
        *out = nullptr;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE SetFocus() override { return S_OK; }
    HRESULT STDMETHODCALLTYPE get_FragmentRoot(IRawElementProviderFragmentRoot **out) override {
        *out = static_cast<IRawElementProviderFragmentRoot *>(this);
        AddRef();
        return S_OK;
    }

    // IRawElementProviderFragmentRoot
    HRESULT STDMETHODCALLTYPE ElementProviderFromPoint(double x, double y, IRawElementProviderFragment **out) override {
        *out = nullptr;
        RECT text = area();
        if (x >= text.left && x < text.right && y >= text.top && y < text.bottom) *out = child();
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetFocus(IRawElementProviderFragment **out) override {
        *out = child();
        return S_OK;
    }

    // IRawElementProviderWindowlessSite: where RichEdit's document sits
    HRESULT STDMETHODCALLTYPE GetAdjacentFragment(NavigateDirection direction, IRawElementProviderFragment **out) override {
        *out = nullptr;
        if (direction == NavigateDirection_Parent) {
            *out = static_cast<IRawElementProviderFragment *>(this);
            AddRef();
        }
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetRuntimeIdPrefix(SAFEARRAY **out) override {
        int ids[] = {UiaAppendRuntimeId, 1};
        *out = SafeArrayCreateVector(VT_I4, 0, 2);
        if (!*out) return E_OUTOFMEMORY;
        for (LONG at = 0; at < 2; at++) SafeArrayPutElement(*out, &at, &ids[at]);
        return S_OK;
    }

    // IRichEditUiaInformation
    HRESULT STDMETHODCALLTYPE GetBoundaryRectangle(UiaRect *rect) override {
        RECT text = area();
        rect->left = text.left;
        rect->top = text.top;
        rect->width = text.right - text.left;
        rect->height = text.bottom - text.top;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE IsVisible() override { return shown() && IsWindowVisible(shown()) ? S_OK : S_FALSE; }

    // IRicheditUiaOverrides: a tree walk asks every element for Value, which would copy a whole log; the document's
    // text is read through its TextPattern instead
    HRESULT STDMETHODCALLTYPE GetPropertyOverrideValue(PROPERTYID id, VARIANT *value) override {
        VariantInit(value);
        if (id == UIA_ValueValuePropertyId) {
            value->vt = VT_BSTR;
            value->bstrVal = SysAllocString(L"");
            return S_OK;
        }
        if (id == UIA_IsValuePatternAvailablePropertyId) {
            value->vt = VT_BOOL;
            value->boolVal = VARIANT_FALSE;
            return S_OK;
        }
        if (id == UIA_NamePropertyId) {
            value->vt = VT_BSTR;
            value->bstrVal = named();
            return S_OK;
        }
        return E_NOTIMPL;
    }

private:
    HWND shown() {
        EnterCriticalSection(&lock);
        HWND host = window;
        LeaveCriticalSection(&lock);
        return host;
    }
    BSTR named() {
        EnterCriticalSection(&lock);
        BSTR copy = SysAllocString(title);
        LeaveCriticalSection(&lock);
        return copy;
    }
    IRawElementProviderFragment *child() {
        EnterCriticalSection(&lock);
        IRawElementProviderFragment *found = document;
        if (found) found->AddRef();
        LeaveCriticalSection(&lock);
        return found;
    }
    RECT area() {
        RECT text{};
        EnterCriticalSection(&lock);
        HWND host = window;
        int left = insetLeft, top = insetTop;
        LeaveCriticalSection(&lock);
        if (!host) return text;
        GetClientRect(host, &text);
        text.left = lesser<LONG>(text.left + left, text.right);
        text.top = lesser<LONG>(text.top + top, text.bottom);
        MapWindowPoints(host, nullptr, reinterpret_cast<POINT *>(&text), 2);
        return text;
    }

    LONG references = 1;
    CRITICAL_SECTION lock;
    HWND window;
    IRawElementProviderSimple *provider = nullptr;
    IRawElementProviderFragment *document = nullptr;
    wchar_t title[MAX_PATH + 16] = L"Text page";
    int insetLeft = 0, insetTop = 0;
};

void Page::placeAccess() {
    if (access) access->place(gutterWidth, top());
}

Page *pageOf(HWND window) { return reinterpret_cast<Page *>(GetWindowLongPtrW(window, GWLP_USERDATA)); }

// fieldProcedure gives Find's field the page's keys: the shell's chords and Ctrl+F, the field keeping its editing ones
LRESULT CALLBACK fieldProcedure(HWND edit, UINT message, WPARAM wParam, LPARAM lParam, UINT_PTR, DWORD_PTR data) {
    auto *page = reinterpret_cast<Page *>(data);
    if (message == WM_KEYDOWN || message == WM_SYSKEYDOWN) {
        int32_t held = modifiers();
        bool editing = held == 2 && (wParam == 'A' || wParam == 'C' || wParam == 'V' || wParam == 'X' || wParam == 'Z' ||
                                     wParam == 'Y' || wParam == VK_LEFT || wParam == VK_RIGHT || wParam == VK_BACK ||
                                     wParam == VK_DELETE || wParam == VK_HOME || wParam == VK_END || wParam == VK_INSERT);
        if (held == 2 && wParam == 'F') {
            SendMessageW(edit, EM_SETSEL, 0, -1);
            return 0;
        }
        if (wParam == VK_UP || wParam == VK_DOWN) {
            page->report(NT_TEXT_STEP, wParam == VK_DOWN ? 1 : -1);
            return 0;
        }
        if ((held & 6) && !editing && wParam != VK_ESCAPE && wParam != VK_RETURN && page->key(wParam)) return 0;
    }
    return DefSubclassProc(edit, message, wParam, lParam);
}

LRESULT CALLBACK pageProcedure(HWND window, UINT message, WPARAM wParam, LPARAM lParam) {
    Page *page = pageOf(window);
    if (!page || !page->text) return DefWindowProcW(window, message, wParam, lParam);
    // the user's own move ends keepHeld's hold on the centred line
    if (message == WM_MOUSEWHEEL || message == WM_MOUSEHWHEEL || message == WM_VSCROLL || message == WM_KEYDOWN ||
        message == WM_LBUTTONDOWN) {
        page->held = -1;
    }
    switch (message) {
    case WM_PAINT: {
        PAINTSTRUCT paint;
        HDC dc = BeginPaint(window, &paint);
        page->paint(dc);
        EndPaint(window, &paint);
        return 0;
    }
    case WM_ERASEBKGND:
        return 1;
    case kAppend:
        page->append(static_cast<int>(wParam));
        return 0;
    case kStyle:
        page->styleMore();
        return 0;
    case kStyleView:
        page->styleView();
        return 0;
    case NT_FIND_NEXT:
        page->report(NT_TEXT_STEP, wParam ? -1 : 1);
        return 0;
    case NT_FIND_CLOSE:
        page->report(NT_TEXT_CLEAR);
        return 0;
    case WM_COMMAND:
        if (reinterpret_cast<HWND>(lParam) == page->field && HIWORD(wParam) == EN_CHANGE && !page->settingField) {
            page->report(NT_TEXT_QUERY);
        }
        return 0;
    case WM_CTLCOLOREDIT: {
        HDC dc = reinterpret_cast<HDC>(wParam);
        SetTextColor(dc, page->foreground);
        SetBkColor(dc, page->background);
        static HBRUSH brush = nullptr;
        static COLORREF brushColor = 0;
        if (!brush || brushColor != page->background) {
            if (brush) DeleteObject(brush);
            brush = CreateSolidBrush(page->background);
            brushColor = page->background;
        }
        return reinterpret_cast<LRESULT>(brush);
    }
    case WM_SIZE:
        page->layoutBar();
        page->layoutGutter();
        page->text->OnTxPropertyBitsChange(TXTBIT_CLIENTRECTCHANGE, TXTBIT_CLIENTRECTCHANGE);
        InvalidateRect(window, nullptr, FALSE);
        return 0;
    case WM_DPICHANGED_AFTERPARENT:
        page->applyFormat();
        return 0;
    case WM_SETCURSOR:
        if (LOWORD(lParam) == HTCLIENT) {
            POINT point;
            GetCursorPos(&point);
            ScreenToClient(window, &point);
            if (point.y < page->barHeight() || page->barAt(point.x, point.y) >= 0) break;
            if (point.x >= page->gutterWidth) {
                page->text->OnTxSetCursor(DVASPECT_CONTENT, -1, nullptr, nullptr, nullptr, nullptr, nullptr, point.x, point.y);
                return TRUE;
            }
        }
        break;
    case WM_GETDLGCODE:
        return DLGC_WANTALLKEYS | DLGC_WANTARROWS | DLGC_WANTCHARS;
    case WM_GETOBJECT:
        if (static_cast<LONG>(lParam) == UiaRootObjectId && page->access) {
            return UiaReturnRawElementProvider(window, wParam, lParam, static_cast<IRawElementProviderSimple *>(page->access));
        }
        return DefWindowProcW(window, message, wParam, lParam);
    case WM_KEYDOWN:
    case WM_SYSKEYDOWN:
        if (page->key(wParam)) return 0;
        if (message == WM_SYSKEYDOWN) break;
        {
            LRESULT result = page->send(message, wParam, lParam);
            page->scrolled();
            return result;
        }
    case WM_MOUSEWHEEL:
        if (GET_KEYSTATE_WPARAM(wParam) & MK_CONTROL) {
            page->report(NT_TEXT_ZOOM, GET_WHEEL_DELTA_WPARAM(wParam) > 0 ? 1 : -1, -1);
            return 0;
        }
        {
            LRESULT result = page->send(message, wParam, lParam);
            page->scrolled();
            return result;
        }
    case kBars:
        if (page->text) page->text->OnTxPropertyBitsChange(TXTBIT_CLIENTRECTCHANGE, TXTBIT_CLIENTRECTCHANGE);
        page->layoutGutter();
        InvalidateRect(window, nullptr, FALSE);
        return 0;
    case WM_LBUTTONDOWN:
    case WM_RBUTTONDOWN:
        if (int bar = page->barAt(GET_X_LPARAM_(lParam), GET_Y_LPARAM_(lParam)); bar >= 0) {
            if (message == WM_LBUTTONDOWN) page->pressBar(bar, GET_X_LPARAM_(lParam), GET_Y_LPARAM_(lParam));
            return 0;
        }
        if (GET_Y_LPARAM_(lParam) < page->barHeight()) {
            if (message == WM_LBUTTONDOWN) page->press(page->buttonAt(GET_X_LPARAM_(lParam), GET_Y_LPARAM_(lParam)));
            return 0;
        }
        SetFocus(window);
        if (message == WM_LBUTTONDOWN) page->pressedAt = {GET_X_LPARAM_(lParam), GET_Y_LPARAM_(lParam)};
        return page->send(message, wParam, lParam);
    case WM_CHAR:
        // the page's own keys, as text.js reads them by character; a read-only page takes no other typing
        if (modifiers() & 6) return 0;
        if (wParam == L'/') {
            nt_text_focus_find(window);
            return 0;
        }
        if (wParam > L' ') page->report(NT_TEXT_CHAR, static_cast<int32_t>(wParam));
        return 0;
    case WM_MOUSEMOVE: {
        if (page->grabbed >= 0) {
            page->drag(GET_X_LPARAM_(lParam), GET_Y_LPARAM_(lParam));
            return 0;
        }
        if (int bar = page->barAt(GET_X_LPARAM_(lParam), GET_Y_LPARAM_(lParam)); bar != page->hotBar) {
            page->hotBar = bar;
            InvalidateRect(window, nullptr, FALSE);
            if (bar >= 0) {
                TRACKMOUSEEVENT track = {sizeof track, TME_LEAVE, window, 0};
                TrackMouseEvent(&track);
            }
        }
        if (page->hotBar >= 0) {
            SetCursor(LoadCursorW(nullptr, reinterpret_cast<LPCWSTR>(IDC_ARROW)));
            return 0;
        }
        int y = GET_Y_LPARAM_(lParam), button = y < page->barHeight() ? page->buttonAt(GET_X_LPARAM_(lParam), y) : kNone;
        if (button != page->hot) {
            page->hot = button;
            RECT bar = {0, 0, 1 << 14, page->barHeight()};
            InvalidateRect(window, &bar, FALSE);
            if (button != kNone) {
                TRACKMOUSEEVENT track = {sizeof track, TME_LEAVE, window, 0};
                TrackMouseEvent(&track);
            }
        }
        if (y < page->barHeight()) {
            SetCursor(LoadCursorW(nullptr, reinterpret_cast<LPCWSTR>(button != kNone && page->enabled(button) ? IDC_HAND : IDC_ARROW)));
            return 0;
        }
        return page->send(message, wParam, lParam);
    }
    case WM_MOUSELEAVE:
        if (page->hot != kNone || page->hotBar >= 0) {
            page->hot = kNone;
            page->hotBar = -1;
            InvalidateRect(window, nullptr, FALSE);
        }
        return 0;
    case WM_VSCROLL: {
        LRESULT result = page->send(message, wParam, lParam);
        // a scroll bar drag pauses at its end, not on every step of it
        if (LOWORD(wParam) != SB_THUMBTRACK) page->scrolled();
        return result;
    }
    case WM_LBUTTONUP: {
        if (page->grabbed >= 0) {
            page->release();
            return 0;
        }
        return page->send(message, wParam, lParam);
    }
    case WM_CAPTURECHANGED:
        if (page->grabbed >= 0 && reinterpret_cast<HWND>(lParam) != window) {
            page->grabbed = -1;
            page->scrolled();
            InvalidateRect(window, nullptr, FALSE);
        }
        return page->send(message, wParam, lParam);
    case WM_TIMER:
        if (wParam == kStyleTimer) {
            KillTimer(window, kStyleTimer);
            page->styleMore();
            return 0;
        }
        if (wParam == kAppendTimer) {
            KillTimer(window, kAppendTimer);
            page->append(page->generation);
            return 0;
        }
        [[fallthrough]];
    case WM_HSCROLL:
    case WM_KEYUP:
    case WM_LBUTTONDBLCLK:
    case WM_RBUTTONUP:
    case WM_SETFOCUS:
    case WM_KILLFOCUS:
        return page->send(message, wParam, lParam);
    default:
        break;
    }
    return DefWindowProcW(window, message, wParam, lParam);
}

void registerClass() {
    static bool registered = false;
    if (registered) return;
    WNDCLASSEXW windowClass{};
    windowClass.cbSize = sizeof windowClass;
    windowClass.style = CS_DBLCLKS;
    windowClass.lpfnWndProc = pageProcedure;
    windowClass.hInstance = GetModuleHandleW(nullptr);
    windowClass.hCursor = LoadCursorW(nullptr, reinterpret_cast<LPCWSTR>(IDC_IBEAM));
    windowClass.lpszClassName = L"agterm-text";
    RegisterClassExW(&windowClass);
    registered = true;
}

}  // namespace

extern "C" int32_t nt_text_available(void) { return services().create ? 1 : 0; }

extern "C" void *nt_text_create(void *parent, nt_text_event_fn events, void *context) {
    const Services &s = services();
    if (!s.create) return nullptr;
    registerClass();
    HWND window = CreateWindowExW(WS_EX_NOPARENTNOTIFY, L"agterm-text", nullptr,
                                  WS_CHILD | WS_VISIBLE | WS_CLIPSIBLINGS, 0, 0, 1, 1,
                                  static_cast<HWND>(parent), nullptr, GetModuleHandleW(nullptr), nullptr);
    if (!window) return nullptr;
    auto *page = new Page();
    page->window = window;
    page->events = events;
    page->context = context;
    page->applyFormat();
    IUnknown *unknown = nullptr;
    if (FAILED(s.create(nullptr, page, &unknown)) || !unknown) {
        DestroyWindow(window);
        delete page;
        return nullptr;
    }
    unknown->QueryInterface(*s.textServices, reinterpret_cast<void **>(&page->text));
    unknown->Release();
    if (!page->text) {
        DestroyWindow(window);
        delete page;
        return nullptr;
    }
    page->text->QueryInterface(kTextDocument2, reinterpret_cast<void **>(&page->document));
    page->send(EM_EXLIMITTEXT, 0, 0x7ffffff0);
    page->send(EM_SETUNDOLIMIT, 0, 0);
    page->text->OnTxInPlaceActivate(nullptr);
    page->access = new Access(window);
    page->access->attach(page->text);
    SetWindowLongPtrW(window, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(page));
    page->field = static_cast<HWND>(nt_find_field_create(window, page->dpi(), 0));
    if (page->field) {
        SetWindowSubclass(page->field, fieldProcedure, kField, reinterpret_cast<DWORD_PTR>(page));
        ShowWindow(page->field, SW_SHOW);
    }
    page->applyFormat();
    return window;
}

extern "C" void nt_text_destroy(void *handle) {
    HWND window = static_cast<HWND>(handle);
    Page *page = pageOf(window);
    SetWindowLongPtrW(window, GWLP_USERDATA, 0);
    if (page) {
        page->events = nullptr;
        if (page->access) {
            UiaReturnRawElementProvider(window, 0, 0, nullptr);
            page->access->detach();
            page->access->Release();
            page->access = nullptr;
        }
        if (page->text) page->text->OnTxInPlaceDeactivate();
        if (page->document) page->document->Release();
        if (page->text) page->text->Release();
        if (page->gutterFont) DeleteObject(page->gutterFont);
        if (page->barFont) DeleteObject(page->barFont);
        if (page->headerFont) DeleteObject(page->headerFont);
        if (page->countFont) DeleteObject(page->countFont);
        if (page->field) RemoveWindowSubclass(page->field, fieldProcedure, kField);
    }
    DestroyWindow(window);
    delete page;
}

extern "C" void nt_text_move(void *handle, int32_t x, int32_t y, int32_t width, int32_t height) {
    SetWindowPos(static_cast<HWND>(handle), nullptr, x, y, greater(width, 1), greater(height, 1),
                 SWP_NOZORDER | SWP_NOACTIVATE);
    // a frame moved to a monitor of another scale places its page again, whether or not the child heard of the change
    Page *page = pageOf(static_cast<HWND>(handle));
    if (page && page->formattedDpi != page->dpi()) page->applyFormat();
}

extern "C" void nt_text_focus(void *handle) { SetFocus(static_cast<HWND>(handle)); }

extern "C" int32_t nt_text_focused(void *handle) { return GetFocus() == static_cast<HWND>(handle) ? 1 : 0; }

extern "C" void nt_text_style(void *handle, const uint16_t *faces, double points, uint32_t background, uint32_t foreground,
                              uint32_t muted, uint32_t rule, uint32_t band, int32_t dark) {
    Page *page = pageOf(static_cast<HWND>(handle));
    if (!page) return;
    const wchar_t *list = faces ? reinterpret_cast<const wchar_t *>(faces) : L"";
    for (const wchar_t *start = list; *start;) {
        const wchar_t *end = wcschr(start, L';');
        size_t length = end ? static_cast<size_t>(end - start) : wcslen(start);
        if (installed(start, length)) {
            wcsncpy_s(page->face, start, length);
            break;
        }
        if (!end) break;
        start = end + 1;
    }
    page->points = points > 0 ? points : 10;
    page->background = colorref(background);
    page->foreground = colorref(foreground);
    page->gutterColor = colorref(muted);
    page->ruleColor = colorref(rule);
    page->bandColor = colorref(band);
    SetWindowTheme(page->window, dark ? L"DarkMode_Explorer" : L"Explorer", nullptr);
    // a zoom keeps the line at the top and how far it sits under the bar, scaled, as WebView2's does; RichEdit would
    // keep the pixel offset instead
    LONG top = page->text && page->appended > 0 ? page->offsetAt(page->gutterWidth + 1, page->top() + 1) : -1;
    int before = page->lineHeight();
    LONG start = top >= 0 ? static_cast<LONG>(page->send(EM_LINEINDEX, page->send(EM_EXLINEFROMCHAR, 0, top), 0)) : -1;
    int inside = start >= 0 ? page->position(start).y - page->top() : 0;
    page->applyFormat();
    if (start >= 0) {
        page->scrollLineTo(start, page->top() + MulDiv(inside, page->lineHeight(), greater(before, 1)));
        InvalidateRect(page->window, nullptr, FALSE);
    }
}

bool Page::image(int ordinal, const uint8_t *bytes, int32_t length, double widest, const wchar_t *alt) {
    LONG at = -1;
    for (size_t index = 0, seen = 0; index < content.size(); index++) {
        if (content[index] != 0xE000) continue;
        if (seen++ == static_cast<size_t>(ordinal)) {
            at = static_cast<LONG>(index);
            break;
        }
    }
    if (at < 0 || !document || !bytes || length <= 0) return false;
    IWICImagingFactory *factory = nullptr;
    IStream *source = nullptr, *png = nullptr;
    IWICBitmapDecoder *decoder = nullptr;
    IWICBitmapFrameDecode *frame = nullptr;
    IWICBitmapFlipRotator *rotator = nullptr;
    IWICFormatConverter *converter = nullptr;
    IWICBitmapEncoder *encoder = nullptr;
    IWICBitmapFrameEncode *target = nullptr;
    bool done = false;
    UINT width = 0, height = 0;
    do {
        if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&factory)))) break;
        source = SHCreateMemStream(bytes, static_cast<UINT>(length));
        if (!source || FAILED(factory->CreateDecoderFromStream(source, nullptr, WICDecodeMetadataCacheOnDemand, &decoder))) break;
        if (FAILED(decoder->GetFrame(0, &frame))) break;
        IWICBitmapSource *shown = frame;
        // RichEdit draws a JPEG as stored; its EXIF orientation turns it here
        IWICMetadataQueryReader *reader = nullptr;
        UINT orientation = 1;
        if (SUCCEEDED(frame->GetMetadataQueryReader(&reader)) && reader) {
            PROPVARIANT value;
            PropVariantInit(&value);
            if (SUCCEEDED(reader->GetMetadataByName(L"/app1/ifd/{ushort=274}", &value)) && value.vt == VT_UI2) orientation = value.uiVal;
            PropVariantClear(&value);
            reader->Release();
        }
        WICBitmapTransformOptions turn = WICBitmapTransformRotate0;
        switch (orientation) {
        case 2: turn = WICBitmapTransformFlipHorizontal; break;
        case 3: turn = WICBitmapTransformRotate180; break;
        case 4: turn = WICBitmapTransformFlipVertical; break;
        case 5: turn = static_cast<WICBitmapTransformOptions>(WICBitmapTransformRotate90 | WICBitmapTransformFlipHorizontal); break;
        case 6: turn = WICBitmapTransformRotate90; break;
        case 7: turn = static_cast<WICBitmapTransformOptions>(WICBitmapTransformRotate270 | WICBitmapTransformFlipHorizontal); break;
        case 8: turn = WICBitmapTransformRotate270; break;
        default: break;
        }
        if (turn != WICBitmapTransformRotate0 && SUCCEEDED(factory->CreateBitmapFlipRotator(&rotator)) &&
            SUCCEEDED(rotator->Initialize(frame, turn))) {
            shown = rotator;
        }
        if (FAILED(factory->CreateFormatConverter(&converter)) ||
            FAILED(converter->Initialize(shown, GUID_WICPixelFormat32bppBGRA, WICBitmapDitherTypeNone, nullptr, 0, WICBitmapPaletteTypeCustom))) {
            break;
        }
        converter->GetSize(&width, &height);
        png = SHCreateMemStream(nullptr, 0);
        if (!png || FAILED(factory->CreateEncoder(GUID_ContainerFormatPng, nullptr, &encoder)) ||
            FAILED(encoder->Initialize(png, WICBitmapEncoderNoCache)) || FAILED(encoder->CreateNewFrame(&target, nullptr)) ||
            FAILED(target->Initialize(nullptr)) || FAILED(target->SetSize(width, height))) {
            break;
        }
        WICPixelFormatGUID format = GUID_WICPixelFormat32bppBGRA;
        if (FAILED(target->SetPixelFormat(&format)) || FAILED(target->WriteSource(converter, nullptr)) || FAILED(target->Commit()) ||
            FAILED(encoder->Commit())) {
            break;
        }
        LARGE_INTEGER zero{};
        png->Seek(zero, STREAM_SEEK_SET, nullptr);
        done = true;
    } while (false);
    if (done && width > 0 && height > 0) {
        // page.css's max-width: 100%, in CSS pixels as HIMETRIC, at the RTF's own scale
        double cssWidth = width, cssHeight = height;
        // the column less the paragraph's indent: a picture in a list item starts right of the bullet
        ITextRange *line = nullptr;
        if (widest > 0 && SUCCEEDED(document->Range(at, at, &line)) && line) {
            ITextPara *para = nullptr;
            float indent = 0, first = 0;
            if (SUCCEEDED(line->GetPara(&para)) && para) {
                para->GetLeftIndent(&indent);
                para->GetFirstLineIndent(&first);
                para->Release();
            }
            line->Release();
            widest = greater(widest - greater(indent + first, 0.0f) * 96 / 72 / kMarkdownUnit, 60.0);
        }
        if (widest > 0 && cssWidth > widest) {
            cssHeight = cssHeight * widest / cssWidth;
            cssWidth = widest;
        }
        // the picture goes in after its U+E000, which then goes: the text keeps its length, so the offsets read at load
        // still hold for the next picture, the links and the blocks. A link whose only text is the picture goes with its
        // emptied field on either side, and SetURL on the picture did not bring it back (862y)
        ITextRange2 *range = nullptr, *placeholder = nullptr;
        if (SUCCEEDED(document->Range2(at + 1, at + 1, &range)) && range) {
            BSTR name = SysAllocString(alt ? alt : L"");
            BSTR gone = SysAllocString(L""), blank = SysAllocString(L"\u200B");
            editable([&] {
                HRESULT put = range->InsertImage(static_cast<long>(cssWidth * kMarkdownUnit * 2540 / 96 + 0.5),
                                                 static_cast<long>(cssHeight * kMarkdownUnit * 2540 / 96 + 0.5), 0, TA_BASELINE, name, png);
                done = SUCCEEDED(put);
                if (SUCCEEDED(document->Range2(at, at + 1, &placeholder)) && placeholder) {
                    placeholder->SetText(done ? gone : blank);
                    placeholder->Release();
                }
            });
            SysFreeString(blank);
            SysFreeString(gone);
            SysFreeString(name);
            range->Release();
            InvalidateRect(window, nullptr, FALSE);
        } else {
            done = false;
        }
    }
    if (target) target->Release();
    if (encoder) encoder->Release();
    if (png) png->Release();
    if (converter) converter->Release();
    if (rotator) rotator->Release();
    if (frame) frame->Release();
    if (decoder) decoder->Release();
    if (source) source->Release();
    if (factory) factory->Release();
    return done;
}

extern "C" void nt_text_markdown(void *handle, const uint16_t *rtf, int32_t length, int32_t generation, const uint32_t *decor) {
    Page *page = pageOf(static_cast<HWND>(handle));
    if (!page || !page->text) return;
    if (decor) {
        auto color = [](uint32_t rgb) { return RGB((rgb >> 16) & 0xFF, (rgb >> 8) & 0xFF, rgb & 0xFF); };
        page->decorRule = color(decor[0]);
        page->accentColor = color(decor[1]);
        page->tintColor = color(decor[2]);
    }
    page->setMarkdown(rtf, length, generation);
}

extern "C" void nt_text_face(void *handle, uint16_t *buffer, int32_t capacity) {
    Page *page = pageOf(static_cast<HWND>(handle));
    if (buffer && capacity > 0) wcsncpy_s(reinterpret_cast<wchar_t *>(buffer), static_cast<size_t>(capacity), page ? page->face : L"Consolas", _TRUNCATE);
}

extern "C" double nt_text_column(void *handle) {
    Page *page = pageOf(static_cast<HWND>(handle));
    if (!page) return 0;
    RECT client;
    GetClientRect(page->window, &client);
    RECT text = page->column(client);
    return (text.right - text.left) * 96.0 / page->dpi() / (page->points / 9.75);
}

extern "C" int32_t nt_text_headings(void *handle, int32_t *starts, int32_t capacity) {
    Page *page = pageOf(static_cast<HWND>(handle));
    if (!page) return 0;
    int32_t count = 0;
    for (size_t index = 0; index < page->blocks.size(); index++) {
        if (page->blocks[index].kind != Page::Decor::heading) continue;
        if (starts && count < capacity) starts[count] = static_cast<int32_t>(page->blocks[index].start);
        count++;
    }
    return count;
}

extern "C" int32_t nt_text_first_in_view(void *handle) {
    Page *page = pageOf(static_cast<HWND>(handle));
    if (!page || !page->text || page->appended == 0) return 0;
    RECT client;
    GetClientRect(page->window, &client);
    return page->offsetAt(page->column(client).left + 1, page->top() + 1);
}

extern "C" void nt_text_headings_bar(void *handle, const uint16_t *name, const uint16_t *place) {
    Page *page = pageOf(static_cast<HWND>(handle));
    if (!page) return;
    wcsncpy_s(page->headingName, name ? reinterpret_cast<const wchar_t *>(name) : L"", _TRUNCATE);
    wcsncpy_s(page->headingPlace, place ? reinterpret_cast<const wchar_t *>(place) : L"", _TRUNCATE);
    page->layoutBar();
    RECT bar = {0, 0, 0, page->barHeight()};
    GetClientRect(page->window, &bar);
    bar.bottom = page->barHeight();
    InvalidateRect(page->window, &bar, FALSE);
}

extern "C" void nt_text_scroll_to(void *handle, int32_t offset) {
    Page *page = pageOf(static_cast<HWND>(handle));
    if (!page || !page->text) return;
    page->scrollLineTo(offset, page->top());
    InvalidateRect(page->window, nullptr, FALSE);
}

extern "C" int32_t nt_text_document(void *handle, uint16_t *buffer, int32_t capacity) {
    Page *page = pageOf(static_cast<HWND>(handle));
    if (!page) return 0;
    int32_t length = static_cast<int32_t>(page->content.size());
    if (buffer && capacity >= length) memcpy(buffer, page->content.data(), static_cast<size_t>(length) * sizeof(uint16_t));
    return length;
}

extern "C" int32_t nt_text_image(void *handle, int32_t ordinal, const uint8_t *bytes, int32_t length, double widest, const uint16_t *alt) {
    Page *page = pageOf(static_cast<HWND>(handle));
    return page && page->image(ordinal, bytes, length, widest, reinterpret_cast<const wchar_t *>(alt)) ? 1 : 0;
}

extern "C" void nt_text_set(void *handle, const uint16_t *text, int32_t length, int32_t gutter, int32_t line, int32_t generation) {
    Page *page = pageOf(static_cast<HWND>(handle));
    if (page) page->set(text, length, gutter != 0, line, generation);
}

extern "C" void nt_text_bar(void *handle, int32_t wrapped, const uint16_t *counter, int32_t matches, int32_t query) {
    Page *page = pageOf(static_cast<HWND>(handle));
    if (!page) return;
    page->wrapped = wrapped != 0;
    wcsncpy_s(page->counter, counter ? reinterpret_cast<const wchar_t *>(counter) : L"", _TRUNCATE);
    page->hasMatches = matches != 0;
    page->hasQuery = query != 0;
    RECT bar = {0, 0, 1 << 14, page->barHeight()};
    InvalidateRect(page->window, &bar, FALSE);
}

extern "C" int32_t nt_text_query(void *handle, uint16_t *buffer, int32_t capacity) {
    Page *page = pageOf(static_cast<HWND>(handle));
    if (!page || !page->field || capacity <= 0) return 0;
    int length = GetWindowTextLengthW(page->field);
    if (length >= capacity) return length;
    return GetWindowTextW(page->field, reinterpret_cast<wchar_t *>(buffer), capacity);
}

extern "C" void nt_text_set_query(void *handle, const uint16_t *query) {
    Page *page = pageOf(static_cast<HWND>(handle));
    if (!page || !page->field) return;
    page->settingField = true;
    SetWindowTextW(page->field, query ? reinterpret_cast<const wchar_t *>(query) : L"");
    page->settingField = false;
}

extern "C" void nt_text_focus_find(void *handle) {
    Page *page = pageOf(static_cast<HWND>(handle));
    if (!page || !page->field) return;
    SetFocus(page->field);
    SendMessageW(page->field, EM_SETSEL, 0, -1);
}

extern "C" void nt_text_blur_find(void *handle) {
    Page *page = pageOf(static_cast<HWND>(handle));
    if (page && page->field && GetFocus() == page->field) SetFocus(page->window);
}

extern "C" void nt_text_set_wrap(void *handle, int32_t wrapped) {
    Page *page = pageOf(static_cast<HWND>(handle));
    if (page) page->setWrap(wrapped != 0);
}

extern "C" void nt_text_marks(void *handle, const int32_t *starts, const int32_t *lengths, int32_t count, int32_t current,
                              uint32_t match, uint32_t currentBack, uint32_t currentText) {
    Page *page = pageOf(static_cast<HWND>(handle));
    if (!page) return;
    size_t total = static_cast<size_t>(greater(count, 0));
    page->matchStarts.assign(reinterpret_cast<const LONG *>(starts), total);
    page->matchLengths.assign(reinterpret_cast<const LONG *>(lengths), total);
    page->current = current;
    page->matchColor = colorref(match);
    page->currentColor = colorref(currentBack);
    page->currentText = colorref(currentText);
    page->showCurrent();
    InvalidateRect(page->window, nullptr, FALSE);
}

extern "C" void nt_text_reveal(void *handle, int32_t start, int32_t length) {
    Page *page = pageOf(static_cast<HWND>(handle));
    if (page) page->reveal(start, length);
}

extern "C" int32_t nt_text_top(void *handle) {
    Page *page = pageOf(static_cast<HWND>(handle));
    if (!page) return 0;
    // text.js's pick: the first match whose top is at or below the bar; a line cut by the view's top is above it
    LONG first = page->offsetAt(page->gutterWidth + 1, page->top() + 1);
    size_t line = upperBound(page->lineStarts, first);
    line = line > 0 ? line - 1 : 0;
    if (line < page->lineStarts.size() && page->position(page->lineStarts[line]).y < page->barHeight() && line + 1 < page->lineStarts.size()) {
        return page->lineStarts[line + 1];
    }
    return first;
}

extern "C" void nt_text_name(void *handle, const uint16_t *file) {
    Page *page = pageOf(static_cast<HWND>(handle));
    if (page && page->access) page->access->name(reinterpret_cast<const wchar_t *>(file));
}

extern "C" void nt_text_log_bar(void *handle, int32_t following, const uint16_t *notes, uint32_t amber) {
    Page *page = pageOf(static_cast<HWND>(handle));
    if (!page) return;
    bool resumed = following && !page->following;
    page->log = true;
    page->following = following != 0;
    wcsncpy_s(page->notes, notes ? reinterpret_cast<const wchar_t *>(notes) : L"", _TRUNCATE);
    page->amber = colorref(amber);
    page->layoutBar();
    if (resumed) page->scrollEnd();
    InvalidateRect(page->window, nullptr, FALSE);
}

extern "C" void nt_text_update(void *handle, const uint16_t *text, int32_t length, int32_t dropped) {
    Page *page = pageOf(static_cast<HWND>(handle));
    if (page) page->update(text, length, dropped);
}

extern "C" void nt_text_top_of_text(void *handle) {
    Page *page = pageOf(static_cast<HWND>(handle));
    if (!page) return;
    page->send(WM_VSCROLL, SB_TOP, 0);
    InvalidateRect(page->window, nullptr, FALSE);
}

extern "C" int32_t nt_text_runs(void *handle, const int32_t *starts, const int32_t *lengths, const uint32_t *foregrounds,
                                const uint32_t *backgrounds, const int32_t *flags, int32_t count, int32_t again) {
    Page *page = pageOf(static_cast<HWND>(handle));
    if (!page) return 0;
    double began = Page::now();
    page->styleStarted = began;
    page->runs.clear();
    page->runs.reserve(static_cast<size_t>(greater(count, 0)));
    for (int32_t at = 0; at < count; at++) page->runs.push_back({starts[at], lengths[at], foregrounds[at], backgrounds[at], flags[at]});
    if (again) {
        // 2: a new default format already returned the text to the page's look
        if (again != 2) page->unstyle(0, static_cast<LONG>(page->appended));
        page->styled = 0;
    }
    // the screen in view first, then the rest from the top in slices
    page->styleView();
    if (page->styled < page->appended && !page->stylePosted) {
        page->stylePosted = true;
        page->styleNext();
    }
    if (page->currentStart >= 0) page->recolor(page->currentStart, page->currentLength, page->currentText);
    InvalidateRect(page->window, nullptr, FALSE);
    if (page->styled >= page->appended) {
        page->report(NT_TEXT_STYLED, static_cast<int32_t>(Page::now() - began));
        page->styleStarted = 0;
    }
    return static_cast<int32_t>(Page::now() - began);
}

extern "C" void nt_text_expand_bar(void *handle, const uint16_t *caption) {
    Page *page = pageOf(static_cast<HWND>(handle));
    if (!page) return;
    wcsncpy_s(page->expandCaption, caption ? reinterpret_cast<const wchar_t *>(caption) : L"", _TRUNCATE);
    page->layoutBar();
    InvalidateRect(page->window, nullptr, FALSE);
}

extern "C" void nt_text_numbers(void *handle, const int32_t *numbers, int32_t count) {
    Page *page = pageOf(static_cast<HWND>(handle));
    if (!page) return;
    page->numbers.assign(numbers, static_cast<size_t>(greater(count, 0)));
    page->layoutGutter();
    InvalidateRect(page->window, nullptr, FALSE);
}

extern "C" void nt_text_header(void *handle, int32_t on) {
    Page *page = pageOf(static_cast<HWND>(handle));
    if (!page) return;
    page->header = on != 0;
    InvalidateRect(page->window, nullptr, FALSE);
}

#pragma once

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// A text or log page drawn without a browser (#862): windowless RichEdit (msftedit's text services) in a child window of
// the page frame, with the line-number gutter painted beside it. Every call is on the window's thread.

// The events a page reports through its nt_text_event_fn: what the page cannot handle itself goes to the shell.
#define NT_TEXT_ESCAPE 1  // Esc or Ctrl+. the page left unhandled
#define NT_TEXT_FIND 2    // Ctrl+F
#define NT_TEXT_RELOAD 3  // F5 or Ctrl+R
#define NT_TEXT_ZOOM 4    // Ctrl+wheel or Ctrl+plus, minus or 0: a is +1, -1 or 0 to reset; b a key's milliseconds in the queue, -1 for the wheel
#define NT_TEXT_KEY 5     // any other key with Ctrl or Alt: a is the virtual key, b the modifiers (1 Shift, 2 Ctrl, 4 Alt)
#define NT_TEXT_LOADED 6  // the whole text nt_text_set gave is in the page: a is its generation
#define NT_TEXT_QUERY 7   // the Find field's text changed; nt_text_query reads it
#define NT_TEXT_STEP 8    // to the next match (a 1) or the previous one (a -1): Enter, Shift+Enter, the bar's arrows, n, N
#define NT_TEXT_CLEAR 9   // Esc in Find or the bar's close button: the search empties
#define NT_TEXT_WRAP 10   // the bar's Wrap button or w
#define NT_TEXT_CHAR 11   // a bare key the page has a use for, typed outside Find: a is the character (a log's Home and End: g, G)
#define NT_TEXT_FOLLOW 12 // a log's Follow button
#define NT_TEXT_HEADINGS 18 // a markdown page's Headings button
#define NT_TEXT_MOVED 19    // a markdown page scrolled: a is the offset of the first character in view
#define NT_TEXT_COLUMN 20   // a markdown page's column changed width (a resize, a zoom): nt_text_column reads it
#define NT_TEXT_LINK 17    // a markdown page's link was clicked: a is its place among the document's links, from 0
#define NT_TEXT_STYLED 16  // every run nt_text_runs gave is applied: a is the milliseconds since the call
#define NT_TEXT_PAINTED 15 // the first paint with text after nt_text_set: a is its generation
#define NT_TEXT_EXPAND 14 // the bar's Expand (Columns) button
#define NT_TEXT_SCROLLED 13 // the user scrolled a log's view away from its end (a 0) or back to it (a 1)
typedef void (*nt_text_event_fn)(void *context, int32_t event, int32_t a, int32_t b);

// nt_text_available is 1 when msftedit.dll gives windowless text services, which a page needs to be drawn natively.
int32_t nt_text_available(void);
// nt_text_create makes a page in `parent`, hidden until moved; nullptr when RichEdit cannot start.
void *nt_text_create(void *parent, nt_text_event_fn events, void *context);
void nt_text_destroy(void *page);
void nt_text_move(void *page, int32_t x, int32_t y, int32_t width, int32_t height);
void nt_text_focus(void *page);
int32_t nt_text_focused(void *page);
// nt_text_style sets the font, the first installed of `faces` (separated by ';') `points` high, and the colors as
// 0xRRGGBB: the text's, the gutter's numbers, its rule and the target line's band; `dark` themes the scroll bars.
void nt_text_style(void *page, const uint16_t *faces, double points, uint32_t background, uint32_t foreground,
                   uint32_t muted, uint32_t rule, uint32_t band, int32_t dark);
// nt_text_set shows `text` (UTF-16, '\n' between lines, which the page shows as RichEdit's paragraphs, one unit each, so
// offsets stay the caller's), with the line-number gutter when `gutter` is 1, and line `line` (from 1, 0 for none)
// marked and scrolled into view. The first screen shows at once and the rest follows between messages; NT_TEXT_LOADED
// with `generation` reports it all in.
void nt_text_set(void *page, const uint16_t *text, int32_t length, int32_t gutter, int32_t line, int32_t generation);

// nt_text_bar draws the bar's state: the Wrap button's, the counter beside Find ("3 of 7", "no matches" or empty), and
// whether the arrows (`matches`) and the close button (`query`) can act.
void nt_text_bar(void *page, int32_t wrapped, const uint16_t *counter, int32_t matches, int32_t query);
// nt_text_query copies the Find field's text into `buffer` (`capacity` units with its terminator) and returns its length.
int32_t nt_text_query(void *page, uint16_t *buffer, int32_t capacity);
// nt_text_set_query puts `query` in Find without reporting it back, as a control command sets it.
void nt_text_set_query(void *page, const uint16_t *query);
// nt_text_focus_find gives Find the keys with its text selected; nt_text_blur_find gives them back to the text.
void nt_text_focus_find(void *page);
void nt_text_blur_find(void *page);
// nt_text_set_wrap wraps long lines or stops, keeping the line at the top of the view there.
void nt_text_set_wrap(void *page, int32_t wrapped);
// nt_text_marks shows `count` matches, `starts` and `lengths` in UTF-16 units of the shown text, `current` (-1 for none)
// in the current match's colors; `match` and `current` backgrounds and `currentText` as 0xRRGGBB.
void nt_text_marks(void *page, const int32_t *starts, const int32_t *lengths, int32_t count, int32_t current,
                   uint32_t match, uint32_t currentBack, uint32_t currentText);
// nt_text_reveal scrolls the range into the middle of the view when it is out of view.
void nt_text_reveal(void *page, int32_t start, int32_t length);
// nt_text_log_bar makes the page a log's: Follow on or paused, and `notes` beside it; `amber` (0xRRGGBB) colors a paused
// Follow. A following log keeps its end in view.
void nt_text_log_bar(void *page, int32_t following, const uint16_t *notes, uint32_t amber);
// nt_text_update shows a log's new text, appended when the old text only grew; otherwise a paused page keeps its top
// line, less the `dropped` lines cut from the head, and -1 (the file was replaced) shows the new text from its start.
void nt_text_update(void *page, const uint16_t *text, int32_t length, int32_t dropped);
// nt_text_top_of_text scrolls to the text's first line.
void nt_text_top_of_text(void *page);
// nt_text_runs styles the text from its SGR codes: `count` runs in UTF-16 offsets of the shown text, colors as 0xRRGGBB
// or 0xFFFFFFFF for the page's own, and flags (1 bold, 2 italic). A part of the text that arrives later takes its runs as it lands; `again`
// first returns the whole text to the page's look, for a theme change, and
// 2 starts over on text a new size already returned to it. The screen in view is colored at once and the rest
// in slices of at most 20 ms between messages; NT_TEXT_STYLED says when all are in. Returns the milliseconds it took.
int32_t nt_text_runs(void *page, const int32_t *starts, const int32_t *lengths, const uint32_t *foregrounds,
                     const uint32_t *backgrounds, const int32_t *flags, int32_t count, int32_t again);
// nt_text_expand_bar shows Expand after Wrap with `caption` ("Expand: on", "Columns: off"), or no Expand when empty.
void nt_text_expand_bar(void *page, const uint16_t *caption);
// nt_text_numbers numbers the gutter by `numbers`, the file line each shown line starts or 0 for none, as an expanded
// page's records span several shown lines; set after nt_text_set, which numbers every line again.
void nt_text_numbers(void *page, const int32_t *numbers, int32_t count);
// nt_text_header pins the text's first line under the bar, bold, once the view leaves the top: an expanded table's
// header row.
void nt_text_header(void *page, int32_t on);
// nt_text_name names the page in UI Automation for its file: "Text page: <file>".
void nt_text_name(void *page, const uint16_t *file);
// nt_text_top is the offset of the first character in view, below the bar.
int32_t nt_text_top(void *page);
// a markdown page (#862 step 2): nt_text_markdown shows `rtf` (MarkdownRTF's) in a centred column; nt_text_column is that
// column's width in CSS pixels at the page's zoom; nt_text_document copies the document's text as RichEdit holds it, what
// Find searches, and answers its length; nt_text_image puts picture `ordinal` (the ordinal-th U+E000) in, 1 when it did
// `decor` is the rule, accent and tint colors (0xRRGGBB) of what the page draws round paragraphs: rules, quote bars, code
void nt_text_markdown(void *page, const uint16_t *rtf, int32_t length, int32_t generation, const uint32_t *decor);
double nt_text_column(void *page);
// nt_text_face copies the code face nt_text_style found installed
void nt_text_face(void *page, uint16_t *buffer, int32_t capacity);
int32_t nt_text_document(void *page, uint16_t *buffer, int32_t capacity);
// nt_text_headings_bar shows a markdown page's Headings button with the current heading's `name` and `place` ("3/8"),
// or none when `name` is empty
void nt_text_headings_bar(void *page, const uint16_t *name, const uint16_t *place);
// nt_text_headings writes where each heading paragraph of a markdown page starts, by MarkdownRTF's mark, and returns
// how many there are
int32_t nt_text_headings(void *page, int32_t *starts, int32_t capacity);
// nt_text_first_in_view is the offset of a markdown page's first character in view, as NT_TEXT_MOVED reports it
int32_t nt_text_first_in_view(void *page);
// nt_text_scroll_to puts the line holding `offset` at the top of the view
void nt_text_scroll_to(void *page, int32_t offset);
int32_t nt_text_image(void *page, int32_t ordinal, const uint8_t *bytes, int32_t length, double widest, const uint16_t *alt);

#ifdef __cplusplus
}
#endif

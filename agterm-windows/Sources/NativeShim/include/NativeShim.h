#pragma once

#include <stdbool.h>
#include <stdint.h>
#include "NativeText.h"

#ifdef __cplusplus
extern "C" {
#endif

// One terminal drawn natively: libghostty-vt parses the program's output, and Direct2D with DirectWrite draws the
// grid into a window. Every call is on the window's thread.
typedef struct nt_terminal nt_terminal;
typedef void (*nt_reply_fn)(void *context, const uint8_t *bytes, uint32_t length);

void nt_init_process(void);
// nt_monitor_dpi is the DPI of the monitor nearest the screen point, for sizing a window before it moves there.
uint32_t nt_monitor_dpi(int32_t x, int32_t y);

/// nt_monitor is a display as `window.move --display` numbers them: its rectangle, its work area and its DPI.
typedef struct nt_monitor {
    int32_t left, top, right, bottom;
    int32_t work_left, work_top, work_right, work_bottom;
    uint32_t dpi;
} nt_monitor;

/// nt_monitors fills `out` with up to `capacity` displays, the primary first, and returns how many it filled.
int32_t nt_monitors(nt_monitor *out, int32_t capacity);
// The launch banner, on a thread of its own so it paints while the main thread starts the app. nt_splash_status sets
// its line and nt_splash_close ends it; both are safe from any thread and after the banner is gone.
void nt_splash_show(void);
void nt_splash_status(const uint16_t *text);
void nt_splash_close(void);
// Appends unhandled exceptions and UCRT invalid-parameter aborts to `path` before the process dies.
void nt_install_crash_log(const uint16_t *path);
// nt_create returns NULL with the reason in `error` when the core or the renderer cannot start.
nt_terminal *nt_create(void *window, const uint16_t *font, float points, uint16_t *error, int32_t error_capacity);
void nt_destroy(nt_terminal *terminal);
// nt_resize takes the client size in pixels and gives the grid that fits it.
void nt_resize(nt_terminal *terminal, int32_t width, int32_t height, int32_t *columns, int32_t *rows,
               nt_reply_fn reply, void *context);
void nt_set_dpi(nt_terminal *terminal, uint32_t dpi);
// nt_feed parses program output; `reply` receives what the terminal answers back (device reports, cursor position).
void nt_feed(nt_terminal *terminal, const uint8_t *bytes, uint32_t length, nt_reply_fn reply, void *context);
void nt_paint(nt_terminal *terminal);
// nt_scroll moves the view `lines` back into the scrollback (negative toward the live screen).
void nt_scroll(nt_terminal *terminal, int32_t lines);
void nt_scroll_to_bottom(nt_terminal *terminal);
void nt_set_focus(nt_terminal *terminal, int32_t focused);
int32_t nt_bracketed_paste(nt_terminal *terminal);
// nt_cursor_column is the cursor's zero-based column on the grid.
int32_t nt_cursor_column(nt_terminal *terminal);
// nt_set_cursor sets the cursor DECSCUSR 0, a reset and a fresh screen take, and the cursor now while no program has
// picked its own: `style` is libghostty's GhosttyCursorStyle (0 bar, 1 block, 2 underline, 3 hollow block), `blink` 1 to
// start blinking (DEC mode 12).
void nt_set_cursor(nt_terminal *terminal, int32_t style, int32_t blink);
// nt_set_mute washes the whole frame, the lead cover aside, with the terminal's background at `opacity` (0...1), which
// fades the text and leaves the background as it was: an inactive split pane, or a pane behind a floating overlay. 0 is
// none.
void nt_set_mute(nt_terminal *terminal, float opacity);
// nt_cursor_blink steps the blink: with `restart` it shows the cursor, else it flips the phase while the focused cursor
// blinks and keeps it shown otherwise. The caller's timer paces it.
void nt_cursor_blink(nt_terminal *terminal, int32_t restart);
// nt_application_cursor is DECCKM: arrows, Home and End are SS3 sequences while a program has set it.
int32_t nt_application_cursor(nt_terminal *terminal);
// Selection in client pixels: `mode` 0 selects cells, 1 words, 2 lines; a start without movement selects nothing.
void nt_select_start(nt_terminal *terminal, int32_t x, int32_t y, int32_t mode);
void nt_select_extend(nt_terminal *terminal, int32_t x, int32_t y);
void nt_select_end(nt_terminal *terminal);
void nt_select_clear(nt_terminal *terminal);
int32_t nt_has_selection(nt_terminal *terminal);
// nt_selection_text returns the selection's length in UTF-16 units and writes it when `capacity` holds it all.
int32_t nt_selection_text(nt_terminal *terminal, uint16_t *out, int32_t capacity);
// nt_cell_at is the 1-based cell under a client pixel, as mouse reports count it.
void nt_cell_at(nt_terminal *terminal, int32_t x, int32_t y, int32_t *column, int32_t *row);
// nt_mouse_modes: 1 clicks (?1000), 2 drags (?1002), 4 all motion (?1003), 8 SGR encoding (?1006), 16 alternate screen.
int32_t nt_mouse_modes(nt_terminal *terminal);
// nt_screen_text is the scrollback and the screen, one line per row, written when `capacity` holds it all.
int32_t nt_screen_text(nt_terminal *terminal, uint16_t *out, int32_t capacity);
// nt_reset starts a fresh emulator at the current grid, dropping screen, scrollback, modes and selection.
void nt_reset(nt_terminal *terminal);
void nt_dark_title_bar(void *window, int32_t dark);
void nt_set_app_dark(int32_t dark);
// nt_window_icons gives `window` the app icon at its DPI's sizes; call again after WM_DPICHANGED.
void nt_window_icons(void *window);
// nt_title_bar_text_width is `text`'s width in the menu strip's font at `dpi`, in pixels.
int32_t nt_title_bar_text_width(uint32_t dpi, const uint16_t *text);
// nt_set_app_icon shows icon group `group` (1-based, AppIconColor's order) in every window and from then on.
void nt_set_app_icon(int32_t group);
// nt_set_text gives the shim the app's text for one `shim.*` catalog key; call it at launch, before any window.
void nt_set_text(const char *key, const uint16_t *text);
// nt_app_icon_group is the group nt_set_app_icon chose, for a window that loads the icon itself.
int32_t nt_app_icon_group(void);
// nt_show_title puts the program's title on the terminal's top-level window.
void nt_show_title(nt_terminal *terminal);
// nt_take_attention is 1 once after the program rang the bell.
int32_t nt_take_attention(nt_terminal *terminal);
// nt_take_notification is 1 while an OSC 9 or 777 notification waits, the last one's title and body lengths in the
// length outputs; buffers that hold both take it, and the next call is 0 until another arrives.
int32_t nt_take_notification(nt_terminal *terminal, uint16_t *title, int32_t title_capacity, int32_t *title_length,
                             uint16_t *body, int32_t body_capacity, int32_t *body_length);
// nt_take_progress is 1 once after an OSC 9;4 progress report, the last one's state (0 remove, 1 set, 2 error,
// 3 indeterminate, 4 pause) and percent (-1 when absent) in the outputs; a full reset reports a remove.
int32_t nt_take_progress(nt_terminal *terminal, int32_t *state, int32_t *percent);
// nt_take_naming is 1 once after the program's title (OSC 0/2) or working directory (OSC 7, 9;9, 1337) changed;
// nt_title and nt_pwd return their length in UTF-16 units and write them when `capacity` holds them.
int32_t nt_take_naming(nt_terminal *terminal);
// nt_take_clipboard is 1 while a program's clipboard write (OSC 52, 1337, 5522) waits, the last one's length in
// `length`; a buffer that holds it takes it, and the next call is 0 until another arrives. An empty text clears.
int32_t nt_take_clipboard(nt_terminal *terminal, uint16_t *out, int32_t capacity, int32_t *length);
// nt_clipboard_png returns the open clipboard's image as PNG bytes, writing their count into `length`: the registered "PNG"
// format as it is, else a CF_DIBV5 or CF_DIB encoded through WIC; null with no image. Free them with nt_free_bytes.
uint8_t *nt_clipboard_png(int32_t *length);
void nt_free_bytes(uint8_t *bytes);
int32_t nt_title(nt_terminal *terminal, uint16_t *out, int32_t capacity);
// nt_take_lead_report is a zmx role report (a title under "zmx-role;"), which never becomes the title: -1 when none is
// waiting, else its length, taken once `capacity` holds it.
int32_t nt_take_lead_report(nt_terminal *terminal, uint16_t *out, int32_t capacity);
// nt_set_cover covers the pane with `title` and `hint` (both may be null) while another client leads its daemon; a null
// title uncovers it.
void nt_set_cover(nt_terminal *terminal, const uint16_t *title, const uint16_t *hint);
// nt_set_link_label shows `text`, the target of the link under a Ctrl-held pointer, at the pane's bottom left; null hides it.
void nt_set_link_label(nt_terminal *terminal, const uint16_t *text);
int32_t nt_pwd(nt_terminal *terminal, uint16_t *out, int32_t capacity);
void nt_select_all(nt_terminal *terminal);
// Search reads lines by buffer index, 0 the oldest scrollback line, and selects a match, scrolling it into view.
int32_t nt_line_count(nt_terminal *terminal);
int32_t nt_line_runes(nt_terminal *terminal, int32_t line, uint32_t *runes, int32_t capacity);
void nt_select_cells(nt_terminal *terminal, int32_t line, int32_t column, int32_t cells);
// nt_point_line is the buffer line under a client pixel, as nt_line_runes counts it, and that pixel's 0-based column.
// nt_line_runes writes one rune a cell: 0 blank, UINT32_MAX a wide character's second cell.
int32_t nt_point_line(nt_terminal *terminal, int32_t x, int32_t y, int32_t *column);
// nt_line_wrapped is 1 when the terminal wrapped `line` onto the next one.
int32_t nt_line_wrapped(nt_terminal *terminal, int32_t line);
// nt_line_hyperlink is the OSC 8 target of cell `column` of `line` as UTF-8 bytes, 0 when it has none; the bytes are
// written only when `capacity` holds them all.
int32_t nt_line_hyperlink(nt_terminal *terminal, int32_t line, int32_t column, uint8_t *out, int32_t capacity);
// nt_clear_scrollback drops the scrollback the way ED 3 does, leaving the screen and the program alone.
void nt_clear_scrollback(nt_terminal *terminal);
// nt_set_font_size remeasures the cell; the caller resizes to get the grid that now fits.
void nt_set_font_size(nt_terminal *terminal, float points);
// nt_cell_metrics gives one cell's size and the padding on each side, in pixels.
void nt_cell_metrics(nt_terminal *terminal, int32_t *width, int32_t *height, int32_t *padding);
// nt_set_font_family switches to `family`, else Cascadia Mono, else Consolas, and remeasures like nt_set_font_size.
void nt_set_font_family(nt_terminal *terminal, const uint16_t *family);
// nt_set_theme sets the default colors as 0xRRGGBB; a value above 0xFFFFFF keeps that one's built-in default.
// `palette` is 256 such values, or NULL for the built-in palette.
void nt_set_theme(nt_terminal *terminal, uint32_t foreground, uint32_t background, uint32_t cursor, uint32_t cursor_text,
                  uint32_t selection, const uint32_t *palette);
// nt_set_watermark draws a session background under the cells: the PNG or JPEG at `image`, else `text` rasterized in
// bold and tinted `color` (above 0xFFFFFF the foreground); neither clears it. `fit` is contain, cover, stretch, none;
// `position` 0...8 the anchors row by row from the top left. 0 when the image could not be read.
int32_t nt_set_watermark(nt_terminal *terminal, const uint16_t *image, const uint16_t *text, uint32_t color, float opacity,
                         int32_t fit, int32_t position, int32_t repeat);
// nt_monospace_fonts writes the installed monospaced families, each ended by a newline, when `capacity` holds them all;
// it returns their length in UTF-16 units.
int32_t nt_monospace_fonts(uint16_t *out, int32_t capacity);

// Windows toasts. nt_is_packaged is 1 in an MSIX, whose identity they use; otherwise nt_toast_init registers `app_id`
// under HKCU with `display_name` and the `icon` PNG and takes it as the process's AppUserModelID. A clicked toast posts
// `message` to `window` with its group in lParam, a heap string freed with nt_toast_free.
int32_t nt_is_packaged(void);
int32_t nt_toast_init(void *window, uint32_t message, const uint16_t *app_id, const uint16_t *display_name, const uint16_t *icon);
// nt_toast_show shows toast XML; a later toast with the same tag and group replaces it.
int32_t nt_toast_show(const uint16_t *xml, const uint16_t *tag, const uint16_t *group);
// nt_toast_enabled is 1 when Windows lets this app's toasts show (on for the app, the user and by policy).
int32_t nt_toast_enabled(void);
void nt_toast_remove_group(const uint16_t *group);
void nt_toast_free(void *text);

// The taskbar Jump List (#833). nt_set_app_id takes `app_id` as an unpackaged process's AppUserModelID, before its first
// window, so the windows and the list share it; a packaged one keeps its package's. nt_set_jump_list replaces the
// list's tasks, off the calling thread, with `tasks`: a title, a tab and the arguments `exe` gets, a line each. An
// unpackaged process writes it with ICustomDestinationList under `app_id`, a packaged one with WinRT's JumpList.
void nt_set_app_id(const uint16_t *app_id);
void nt_set_jump_list(const uint16_t *app_id, const uint16_t *exe, const uint16_t *tasks);

// The sidebar and the terminals beside it ask their parent NT_DIVIDER_HIT with WM_NCHITTEST's screen point; a nonzero
// answer passes the pointer through to the parent, which owns the sidebar divider's grab zone over both of them.
#define NT_DIVIDER_HIT 0x8106
// nt_animations_enabled is Windows' Settings ▸ Accessibility ▸ Animation effects, 1 when on.
int32_t nt_animations_enabled(void);
// The find bar: an edit control posting NT_FIND_NEXT (wParam 1 with Shift) on Enter and NT_FIND_CLOSE on Escape to
// its parent; its text changes arrive as the parent's EN_CHANGE.
// The shim's messages sit at WM_APP + 0x100 and up; the Swift side numbers its own WM_APP + n below that.
// The sidebar drawn from SidebarLayout (#720), shown instead of the TreeView with AGTERM_SIDEBAR=own. Rects are in 96-DPI
// units from the content's top, {x, y, width, height}, a zero width for a part the entry lacks.
#define NT_SIDEBAR_SELECTED 1
#define NT_SIDEBAR_MARKED 2
#define NT_SIDEBAR_ENDED 4
#define NT_SIDEBAR_EXPANDED 8
#define NT_SIDEBAR_BLINK 16
// NT_SIDEBAR_TIPPED: the entry is drawn cut short, so hovering it shows its whole name and info line.
#define NT_SIDEBAR_TIPPED 32
// NT_SIDEBAR_PARENT: the entry has entries under it, shown or folded.
#define NT_SIDEBAR_PARENT 64
typedef struct NtSidebarEntry {
    int32_t flags;
    double frame[4], chevron[4], icon[4], name[4], info[4], glyph[4], progress[4];
    const uint16_t *title;
    const uint16_t *info_text;
    const uint32_t *runs;
    int32_t run_count;
    uint16_t icon_code;
    int32_t icon_style;
    const uint16_t *glyph_text;
    uint32_t glyph_rgb, tint_light, tint_dark;
    int32_t tint_parts, progress_state, progress_percent;
    // for UI Automation: the entry's lasting identity, and how deep it is nested
    int64_t tag;
    int32_t depth;
    // tip_text is shown on hover whether or not the entry is cut short; empty for none
    const uint16_t *tip_text;
    // name_weight is the DirectWrite weight the name is drawn in (300 light ... 700 bold), 0 for the regular one
    int32_t name_weight;
    // add is a workspace's add-session "+", drawn only while the pointer is over the entry; empty for none
    double add[4];
} NtSidebarEntry;
// NT_SIDEBAR_CLICK goes to the parent with lParam an NtSidebarPoint: content coordinates, `kind` 1 a click, 2 a double
// click, `keys` 1 Ctrl and 2 Shift; a click is sent on release, when the press did not become a drag. A right click
// reaches it as WM_CONTEXTMENU. NT_SIDEBAR_SCROLLED tells it the view moved.
typedef struct NtSidebarPoint {
    double x, y;
    int32_t kind, keys;
} NtSidebarPoint;
#define NT_SIDEBAR_CLICK 0x8109
#define NT_SIDEBAR_SCROLLED 0x810A
// NT_SIDEBAR_KEY passes a WM_KEYDOWN's virtual key in wParam, NT_SIDEBAR_CHAR a WM_CHAR's UTF-16 unit, both from the
// focused sidebar; the parent does what they mean.
#define NT_SIDEBAR_KEY 0x810B
#define NT_SIDEBAR_CHAR 0x810C
void *nt_sidebar_create(void *parent, uint32_t dpi);
void nt_sidebar_set_dpi(void *view, uint32_t dpi);
// nt_sidebar_set replaces every entry and the content's height, and scrolls to `offset`, clamped.
void nt_sidebar_set(void *view, const NtSidebarEntry *entries, int32_t count, double content_height, double font_size,
                    double info_size, double offset);
double nt_sidebar_offset(void *view);
// nt_sidebar_scroll_to moves the view to `offset`, clamped: gliding there when `animated` and Windows' animations are on.
void nt_sidebar_scroll_to(void *view, double offset, int32_t animated);
void nt_sidebar_focus(void *view);
// nt_sidebar_edit opens a rename's field over `name` (an entry's name rect) holding `text`. Enter, or the field losing the
// keyboard or the view scrolling, sends the parent NT_SIDEBAR_EDITED with wParam 1 and lParam the text; Escape with 0.
#define NT_SIDEBAR_EDITED 0x810D
// NT_SIDEBAR_DRAG asks the parent about a drag, lParam an NtSidebarDrag at a content point. Phase 0: the press there may
// start one, answered 1 to allow; 1: the pointer is over (x, y), filled in with what to show, `ring` an entry index the
// drag would go into, or a line at `line_y` from `line_x` where it would be put, both -1 when it would land nowhere;
// 2 drops there; 3 cancels (Esc, a right click, the mouse lost).
#define NT_SIDEBAR_DRAG 0x810E
typedef struct NtSidebarDrag {
    double x, y;
    int32_t phase;
    int32_t ring;
    double line_x, line_y;
} NtSidebarDrag;
void nt_sidebar_edit(void *view, const double name[4], const uint16_t *text);
int32_t nt_sidebar_editing(void *view);
int32_t nt_sidebar_has_focus(void *view);
double nt_sidebar_viewport(void *view);
void nt_sidebar_blink(void *view, int32_t level);
// nt_sidebar_observe_paint hands each sidebar paint's length in nanoseconds to `observer` (the performance counters); null stops it.
typedef void (*nt_sidebar_painted_fn)(uint64_t nanoseconds);
void nt_sidebar_observe_paint(nt_sidebar_painted_fn observer);
// nt_sidebar_progress_frame moves the indeterminate bars' segment to `phase` (0-999 along the slide, -1 held in the
// middle) and repaints them; 1 while any entry shows one.
int32_t nt_sidebar_progress_frame(void *view, int32_t phase);
// nt_sidebar_apply_colors repaints the sidebar, its scroll bar and a rename's field in the chrome's current colors.
void nt_sidebar_apply_colors(void *view);
// nt_sidebar_measure gives a line's width and height in 96-DPI units at `size`, its runs styled as an info line's are.
void nt_sidebar_measure(const uint16_t *text, double size, const uint32_t *runs, int32_t run_count, double *width, double *line_height);

#define NT_FIND_NEXT 0x8100
#define NT_FIND_CLOSE 0x8101
void *nt_find_bar_create(void *parent, uint32_t dpi);
void nt_find_bar_set_dpi(void *bar, uint32_t dpi);
// nt_common_controls_activate activates the comctl32 6 context for creating themed controls, such as an EDIT that shows
// a cue banner; on true, nt_common_controls_deactivate(cookie) ends it.
bool nt_common_controls_activate(uintptr_t *cookie);
void nt_common_controls_deactivate(uintptr_t cookie);

// The card dialogs (NativeCard.cpp) are drawn in the chrome palette.
// nt_message_box stands in for MessageBoxW: the MB_OK, MB_OKCANCEL, MB_YESNO and MB_YESNOCANCEL buttons, MB_DEFBUTTONn,
// its IDOK/IDCANCEL/IDYES/IDNO answer, and Esc as MessageBoxW takes it. Icon flags are ignored.
int32_t nt_message_box(void *owner, const uint16_t *text, const uint16_t *caption, uint32_t type);
// nt_ask_dialog asks with one button per entry of `buttons`, its command id from `ids` (null: 100 + its index),
// `initial` the default (Enter), `cancel` what Esc and the close box pick (-1: neither is offered) and `destructive` the
// one drawn red (-1: none). A non-null `verification` adds a check box, its state in `verified`; a non-null `field` a
// one-line field starting with that text, its content in `text` on any answer but `cancel`; `choiceCount` `choices` a
// radio list starting with item `*choice` checked (-1: none), the checked one in `*choice` on an answer. `initial` -1
// has no default button, so Enter answers nothing until a button has focus. `qrSize` rows of `qr` (one byte a module,
// nonzero dark) draw a QR code under the title; while the field holds other text than a non-null `qrText`, `qrNotice`
// stands in its place and the buttons whose index bit `staleButtons` sets are disabled. A card closed by `nt_ask_dialog_close(token)` returns -2; any other
// token than 0 may be closed. Returns the picked index.
int32_t nt_ask_dialog(void *owner, const uint16_t *caption, const uint16_t *instruction, const uint16_t *content,
                      const uint16_t *const *buttons, const int32_t *ids, int32_t count, int32_t initial, int32_t cancel,
                      int32_t destructive, const uint16_t *verification, int32_t *verified, const uint16_t *field,
                      uint16_t *text, int32_t capacity, const uint16_t *const *choices, int32_t choiceCount, int32_t *choice,
                      const uint8_t *qr, int32_t qrSize, const uint16_t *qrText, const uint16_t *qrNotice,
                      uint32_t staleButtons, int32_t token);
// nt_ask_dialog_close takes down the open card `nt_ask_dialog` showed with `token`, unanswered; nothing when none is open.
void nt_ask_dialog_close(int32_t token);
// nt_dialog_row is a form row of nt_ask_dialog_rows: segments (kind 0) are a few push-like radio buttons, a list (1) a
// drop-down list, a check (2) a check box labelled `label` with a dim `detail` beside it. `value` is the chosen option or
// 1 for a ticked box, in and out; a row that is not `enabled` is shown disabled.
typedef struct nt_dialog_row {
    int32_t kind;
    const uint16_t *label;
    const uint16_t *detail;
    const uint16_t *const *options;
    int32_t optionCount;
    int32_t value;
    int32_t enabled;
    int32_t hidden;  // keeps its place in the layout, neither drawn nor reached
} nt_dialog_row;
// nt_dialog_row_changed runs on the card's thread as the user changes row `row` to `value`, before any answer.
typedef void (*nt_dialog_row_changed)(void *context, int32_t row, int32_t value);
// nt_dialog_row_update rewords row `row` of the card whose `changed` is running, gives it `value` and hides or shows it;
// only from inside that callback.
void nt_dialog_row_update(int32_t row, const uint16_t *label, int32_t value, int32_t hidden);
// nt_ask_dialog_rows_reset gives the card `token` names a new set of rows in place of its own, keeping its place on
// screen; `rows` must outlive the card.
void nt_ask_dialog_rows_reset(int32_t token, nt_dialog_row *rows, int32_t rowCount);
// nt_ask_dialog_rows is nt_ask_dialog with `rowCount` form `rows` under the content instead of its field, list and check
// box, `changed` told of each change, the card at the right of its owner when `aside`, and a dim `footnote` at the
// footer's left (null: none), the keyboard on row `focusRow` (-1: the usual first control). Returns the picked index, -2
// for a card `token` closed, the rows' values in `rows`.
int32_t nt_ask_dialog_rows(void *owner, const uint16_t *caption, const uint16_t *instruction, const uint16_t *content,
                           const uint16_t *const *buttons, int32_t count, int32_t initial, int32_t cancel, nt_dialog_row *rows,
                           int32_t rowCount, nt_dialog_row_changed changed, void *context, int32_t aside,
                           const uint16_t *footnote, int32_t token, int32_t focusRow);
// nt_about_card shows the app icon, `title` and `details` (Static text), one link button per entry of `links` that
// opens the matching `targets` URL or path and keeps the card open, an `action` button when it is not null, and `close`,
// which Enter, Esc and the close box press. It returns 1 when `action` was pressed, else 0.
int32_t nt_about_card(void *owner, const uint16_t *caption, const uint16_t *title, const uint16_t *details,
                      const uint16_t *const *links, const uint16_t *const *targets, int32_t count, const uint16_t *action,
                      const uint16_t *close);
// A window of standard controls in the chrome palette. Controls created between nt_skin_controls_begin and
// nt_skin_controls_end are comctl32 6's, which the visual styles reach; nt_skin_window then colors the window, its title
// bar and its controls, and again after nt_set_chrome_colors.
uintptr_t nt_skin_controls_begin(void);
void nt_skin_controls_end(uintptr_t cookie);
void nt_skin_window(void *window);
// nt_track_menu shows a popup menu at a screen point and returns the picked command id, 0 when dismissed.
int32_t nt_track_menu(void *menu, void *owner, int32_t x, int32_t y);

// The palettes: the find bar's field over a list, posting NT_PALETTE_QUERY to its parent when the query changes,
// NT_PALETTE_RUN with the highlighted row (-1 none) on Enter or a click, and NT_PALETTE_CLOSE on Esc (wParam 0) or when
// focus leaves it (1). The arrows, Page Up/Down and Ctrl+J/K move the highlight without the parent.
#define NT_PALETTE_QUERY 0x8102
#define NT_PALETTE_RUN 0x8103
#define NT_PALETTE_CLOSE 0x8104
typedef struct {
    const uint16_t *title, *subtitle, *detail;
    int32_t enabled;
} nt_palette_row;
void *nt_palette_create(void *parent, uint32_t dpi);
void nt_palette_set_dpi(void *palette, uint32_t dpi);
// nt_palette_set_metrics sets the palette's text sizes in pixels at 96 DPI (field and titles, subtitles, shortcut
// hints) and the scale its rows and field take; InterfaceMetrics derives them.
void nt_palette_set_metrics(void *palette, double base, double secondary, double shortcut, double scale);
// nt_palette_open clears the field, shows the panel at `left`, `top` (parent client pixels) and focuses it.
void nt_palette_open(void *palette, const uint16_t *cue, int32_t left, int32_t top, int32_t width);
// nt_palette_show_list shows the rows alone, with no field, leaving focus where it is; clicks do not reach them.
void nt_palette_show_list(void *palette, int32_t left, int32_t top, int32_t width);
void nt_palette_place(void *palette, int32_t left, int32_t top, int32_t width);
// nt_palette_set_query puts `text` in the open palette's field, selected, so the first keystroke replaces it.
void nt_palette_set_query(void *palette, const uint16_t *text);
// nt_palette_set_rows replaces the list, highlighting `selection`; the panel's height follows, up to ten rows.
void nt_palette_set_rows(void *palette, const nt_palette_row *rows, int32_t count, int32_t selection);
int32_t nt_palette_query(void *palette, uint16_t *out, int32_t capacity);
void nt_palette_close(void *palette);
int32_t nt_palette_visible(void *palette);

typedef struct {
    uint32_t chrome_bg, chrome_text, chrome_dim, chrome_accent, chrome_border;
    uint32_t sb_bg, sb_active_text, sb_header_text, sb_dim, sb_highlight;
    uint32_t pal_bg, pal_border, pal_sel;
    uint32_t title_hover, title_pressed, close_hover, close_pressed;
    uint32_t title_inactive, title_disabled, client_bg;
    // sel_text is a selected row's text, on sb_highlight and pal_sel
    uint32_t sel_text;
    int32_t is_dark;
} nt_chrome_palette;
void nt_set_chrome_colors(const nt_chrome_palette *palette);
// nt_set_frame_colors colors the title bar and the sidebar footer, which may keep dark under a light selected theme.
void nt_set_frame_colors(const nt_chrome_palette *palette);
void nt_palette_apply_chrome(void *palette);

// The window's own title bar. A button's `kind` is 0 an action icon, 1 a caption button, 2 close; `state` is 0 at
// rest, 1 hovered, 2 pressed, 3 disabled; `glyph` is an icon font (draw::iconFace) code point; `color` is the glyph's COLORREF,
// 0xFFFFFFFF for the theme's.
typedef struct {
    int32_t left, right;
    uint16_t glyph;
    int32_t kind, state;
    uint32_t color;
} nt_title_button;
// nt_title_bar_paint paints the caption and menu strip above menu_bottom, then the background below them.
typedef struct {
    int32_t left, right;
    const uint16_t *label;
    int32_t lit;
} nt_menu_tab;
/// `icon_width` is the client strip on the left that shows the app icon; `icon_lit` highlights it like a hovered tab.
/// `mark_*` is the window's mark in `[mark_left, mark_right)`: `mark_label` the window's name or NULL, `mark_parts` 0 untinted,
/// 1 a dot of the tint beside the name, 2 the name in a capsule of the tint, the tint being `mark_light`/`mark_dark` RGB.
/// `footer_*` is the sidebar footer's strip, painted in the footer's color; an empty one when the sidebar is hidden.
/// `dashboard`, when not NULL, is the open dashboard drawn below the bar in place of the plain background.
typedef struct nt_dashboard nt_dashboard;
void nt_title_bar_paint(void *window, uint32_t dpi, int32_t height, int32_t menu_bottom, int32_t icon_width, int32_t icon_lit,
                        const uint16_t *title, int32_t title_left, int32_t title_right, const nt_title_button *buttons,
                        int32_t count, int32_t active, const nt_menu_tab *tabs, int32_t tab_count, int32_t mark_left,
                        int32_t mark_right, uint32_t mark_light, uint32_t mark_dark, int32_t mark_parts, const uint16_t *mark_label,
                        int32_t footer_right, int32_t footer_top, int32_t footer_bottom, const nt_dashboard *dashboard);

// The dashboard's cards in client pixels, colors 0xRRGGBB. A card is rounded and framed in `border`, or ringed in
// `foreground` when highlighted; its chip, an empty rectangle for none, is a capsule of `chip_fill` with `chip_label`
// centred in `chip_text`. `cover` 1 (a page) or 2 (a program) draws what hides the pane in its session, with its
// `cover_source` and a page's `cover_title`, in place of the terminal.
typedef struct {
    int32_t left, top, right, bottom;
    int32_t highlighted;
    int32_t chip_left, chip_top, chip_right, chip_bottom;
    uint32_t chip_fill, chip_text;
    const uint16_t *chip_label;
    int32_t cover;
    const uint16_t *cover_source, *cover_title;
} nt_dashboard_card;
struct nt_dashboard {
    uint32_t background, foreground, border;
    float radius, ring;
    const nt_dashboard_card *cards;
    int32_t count;
};
// nt_dashboard_text_width is `text`'s width in a chip's font at `dpi`.
int32_t nt_dashboard_text_width(uint32_t dpi, const uint16_t *text);
// A tooltip over rectangles of `parent`'s client; nt_tooltip_set with an empty text removes the tool `id`.
void *nt_tooltip_create(void *parent);
void nt_tooltip_for_control(void *tip, void *parent, void *control, const uint16_t *text);
void nt_sidebar_button_track(void *window);
// nt_fluent_icons is 1 when the icon glyphs come from Segoe Fluent Icons, which has glyphs Segoe MDL2 Assets lacks.
int32_t nt_fluent_icons(void);
void nt_sidebar_button_paint(intptr_t notification, uint32_t dpi, uint16_t glyph, int32_t checked);
void nt_tooltip_set(void *tip, void *parent, uintptr_t id, int32_t left, int32_t top, int32_t right, int32_t bottom,
                    const uint16_t *text);

// The window's notice bar, laid out by NoticeBar.Layout in its own pixels. Colors are COLORREFs (ChromePalette.colorref); a button's `state` is
// 0 at rest, 1 hovered, 2 pressed; `edge_top`/`edge_bottom` draw the border on the edge that meets the content.
typedef struct {
    int32_t left, right;
    const uint16_t *label;
    int32_t state;
} nt_notice_button;
typedef struct {
    const uint16_t *text;
    const uint16_t *count;
    uint16_t glyph;
    int32_t stripe_right, grip_left, grip_right, icon_left, icon_right, text_left, text_right, count_left, count_right;
    int32_t close_left, close_right, close_state;
    const nt_notice_button *buttons;
    int32_t button_count;
    int32_t edge_top, edge_bottom;
    uint32_t background, text_color, dim, border, accent, button, button_hover, button_pressed;
} nt_notice_bar;
void nt_notice_bar_paint(void *window, uint32_t dpi, const nt_notice_bar *bar);
// nt_notice_bar_text_width is `text`'s width in the bar's font at `dpi`, in pixels.
int32_t nt_notice_bar_text_width(uint32_t dpi, const uint16_t *text);

// A page overlay's frame, laid out by PageStrip.Layout: the `border` color around the panel and, unless `strip` is null,
// the strip `inset` pixels in from the frame's edges, `height` tall with its rule as the last row. Colors are COLORREFs;
// a button's `state` is 0 at rest, 1 hovered, 2 pressed; `glyph` is an icon font (draw::iconFace) code point drawn in `color`,
// unless `text` names a label in the strip's font instead; `fill` is the rounded face a button has at rest, NT_STRIP_NO_FILL
// for none, and its hover and pressed tints are drawn over it.
#define NT_STRIP_NO_FILL 0xFFFFFFFFu
typedef struct {
    int32_t left, right;
    uint16_t glyph;
    int32_t state;
    uint32_t color;
    const uint16_t *text;
    uint32_t fill;
} nt_page_strip_button;
typedef struct {
    int32_t height, label_left, label_right, button_top, button_bottom;
    const uint16_t *identity;
    const uint16_t *title;
    const nt_page_strip_button *buttons;
    int32_t button_count;
    uint32_t background, text, title_color, separator, rule, hover, pressed;
    // title_first draws the title in `text` and then the identity in `title_color`, the title giving up width first
    int32_t title_first;
} nt_page_strip;
void nt_page_frame_paint(void *window, uint32_t dpi, int32_t inset, uint32_t border, const nt_page_strip *strip);
// nt_page_strip_text_width is `text`'s width in the strip's font at `dpi`, in pixels.
int32_t nt_page_strip_text_width(uint32_t dpi, const uint16_t *text);

// A HUD panel's terminal in UI Automation (#863): a group named by the text it shows, its links hyperlinks whose Invoke
// posts NT_HUD_INVOKE (wParam the link's index, lParam its content's generation) to the panel. `rect` is the link's
// first cell to past its last, in the panel's client pixels {left, top, right, bottom}. nt_hud_access_object answers WM_GETOBJECT, 0 before any content.
#define NT_HUD_INVOKE 0x810F
typedef struct nt_hud_link {
    const uint16_t *text;
    const uint16_t *target;
    int32_t rect[4];
} nt_hud_link;
void nt_hud_access_set(void *window, const uint16_t *name, const nt_hud_link *links, int32_t count);
void nt_hud_access_drop(void *window);
intptr_t nt_hud_access_object(void *window, uintptr_t wParam, intptr_t lParam);
// nt_hud_access_target is the target of link `index` of the content `generation` names, as UTF-16 units; 0 once the
// panel's content changed, so an invoke that arrives late opens nothing.
int32_t nt_hud_access_target(void *window, int64_t generation, int32_t index, uint16_t *out, int32_t capacity);

// An ask panel in UI Automation (#834): a dialog named by its title, holding its elements in order, each group's members
// right after it (`parent` is the group's index, -1 the panel). A button's Invoke, a check's Toggle and a radio's Select
// post NT_PANEL_ACT (wParam the element's index, lParam the generation nt_panel_access_set returned) to the panel. `rect`
// is in the panel's client pixels {left, top, right, bottom}; `value` is a list's value, else the element's help text;
// `focus` is the element the keyboard is on, -1 none.
#define NT_PANEL_ACT 0x8110
enum { NT_PANEL_TEXT = 0, NT_PANEL_BUTTON = 1, NT_PANEL_CHECK = 2, NT_PANEL_RADIO = 3, NT_PANEL_GROUP = 4, NT_PANEL_COMBO = 5 };
typedef struct nt_panel_element {
    int32_t kind;
    int32_t parent;
    const uint16_t *name;
    const uint16_t *value;
    const uint16_t *access_key;
    int32_t rect[4];
    int32_t on;
    int32_t enabled;
} nt_panel_element;
int64_t nt_panel_access_set(void *window, const uint16_t *name, const nt_panel_element *elements, int32_t count, int32_t focus);
void nt_panel_access_drop(void *window);
/// nt_panel_access_notify has a screen reader say `text` for the panel `window` published, as it appears.
void nt_panel_access_notify(void *window, const uint16_t *text);
intptr_t nt_panel_access_object(void *window, uintptr_t wParam, intptr_t lParam);

// Page overlays (WebView2) in a child HWND. `state` is 0 loading, 1 loaded, 2 failed; each change posts
// NT_PAGE_STATE to the top-level window, which reads it back.
#define NT_PAGE_STATE 0x8105
// `data_folder` is the WebView2 user data folder; null keeps WebView2's default beside the executable.
// NT_PAGE_SHARED runs InPrivate beside the other shared pages; NT_PAGE_SAVED keeps the saved profile;
// NT_PAGE_ISOLATED runs InPrivate on a profile of its own in the browser of `data_folder`.
#define NT_PAGE_SHARED 0
#define NT_PAGE_SAVED 1
#define NT_PAGE_ISOLATED 2
void *nt_page_create(void *parent, const uint16_t *data_folder, int32_t mode);
// nt_browser_clear removes all website data the persistent pages' profile under `data_folder` holds, then calls `done`
// on this thread with 0, or with the failing HRESULT.
typedef void (*nt_browser_cleared_fn)(void *context, int32_t result);
void nt_browser_clear(const uint16_t *data_folder, nt_browser_cleared_fn done, void *context);
void nt_page_destroy(void *page);
void nt_page_move(void *page, int32_t x, int32_t y, int32_t width, int32_t height);
/// nt_page_focus gives the keyboard to the page's document.
void nt_page_focus(void *page);
/// nt_page_keys_off 1 keeps the keyboard on the page's host while its document gets none, for a page that failed to load:
/// a bare Esc or Ctrl+. there queues PageEscapeKeys's message, and other keys are dropped. 0 gives the document its keys back.
void nt_page_keys_off(void *page, int32_t off);
/// nt_page_keys_are_off is whether `window` is the host of a page whose keys are off.
int32_t nt_page_keys_are_off(void *window);
void nt_page_navigate_file(void *page, const uint16_t *path);
void nt_page_navigate_url(void *page, const uint16_t *url);
/// nt_page_navigate_html loads UTF-16 document HTML in place (NavigateToString).
void nt_page_navigate_html(void *page, const uint16_t *html);
int32_t nt_page_state(void *page);
/// nt_page_focus_find puts the keys in a text page's Find, at once or, on a page still loading, once it has loaded.
void nt_page_focus_find(void *page);
/// nt_page_title returns the UTF-16 length of the document title; writes it when `capacity` holds it all.
int32_t nt_page_title(void *page, uint16_t *out, int32_t capacity);
/// nt_page_error is nt_page_title for the reason a failed page gives.
int32_t nt_page_error(void *page, uint16_t *out, int32_t capacity);
/// nt_page_source is nt_page_title for the address of the document the page shows now (about:blank for HTML text).
int32_t nt_page_source(void *page, uint16_t *out, int32_t capacity);
/// nt_page_history is where the page's history can go: bit 0 back, bit 1 forward; a change posts NT_PAGE_STATE.
int32_t nt_page_history(void *page);
/// nt_page_go steps the history back for a negative `delta`, else forward; 0 when there is nowhere to go.
int32_t nt_page_go(void *page, int32_t delta);
/// nt_page_reload reloads the page shown, as a browser's Reload does.
void nt_page_reload(void *page);
/// nt_page_prewarm starts the browser pages with `data_folder` use and keeps it for the run, so the first page there does
/// not wait for a cold browser start (#994); once per run, nothing for an empty folder.
void nt_page_prewarm(const uint16_t *data_folder);

/// nt_page_start_limit sets how long a page's browser may take to start before the page fails with an error; a navigation
/// or a reload of that page starts it again, and a start that answers late still brings the page up. `late_start`
/// above 0 holds each page's first start back that long (TestHook.pageBrowserLate).
void nt_page_start_limit(uint32_t milliseconds, uint32_t late_start);
/// nt_page_late_release makes a held first start wait until the file at `path` exists instead of `late_start`; null clears it.
void nt_page_late_release(const uint16_t *path);
/// nt_page_failure_card covers a failed page that shows no document with a card: a warning glyph, `title`, `detail` and a
/// `button` that queues `{"agtermPageFailureReload":true}`, in `foreground` on `background` (0xRRGGBB). WebView2's own
/// error page after a failed navigation keeps the view. A null `title` takes the card down. While shown, the card is the
/// page host's UI Automation content, and with the page's keys off Tab puts the keys on its button, Enter or Space presses it.
void nt_page_failure_card(void *page, const uint16_t *title, const uint16_t *detail, const uint16_t *button, uint32_t foreground,
                          uint32_t background);
/// nt_page_card_create makes a hidden card window in `parent` for a page host that draws no failure card of its own (the
/// native text page): nt_page_card_show puts up nt_page_failure_card's card in it (a null `title` hides it), and while
/// shown it holds the keyboard as a failed page's host does. `events` hears NT_PAGE_CARD_RELOAD (a click, Invoke, or
/// Enter or Space on the button Tab focused) and NT_PAGE_CARD_ESCAPE (a bare Esc or Ctrl+.).
#define NT_PAGE_CARD_RELOAD 1
#define NT_PAGE_CARD_ESCAPE 2
typedef void (*nt_page_card_event_fn)(void *context, int32_t event);
void *nt_page_card_create(void *parent, nt_page_card_event_fn events, void *context);
void nt_page_card_show(void *card, const uint16_t *title, const uint16_t *detail, const uint16_t *button, uint32_t foreground,
                       uint32_t background);
void nt_page_card_move(void *card, int32_t x, int32_t y, int32_t width, int32_t height);
int32_t nt_page_card_shown(void *card);
void nt_page_card_focus(void *card);
/// nt_page_card_holds_keys is 1 for `window` a shown card window, whose session's chords the app's loop then runs.
int32_t nt_page_card_holds_keys(void *window);
void nt_page_card_destroy(void *card);
/// nt_page_start_took is how long the page's browser took to start, in milliseconds; 0 until it has.
uint32_t nt_page_start_took(void *page);
/// nt_page_configure applies to every later navigation: `scripts` (or null) runs at DOMContentLoaded through
/// ExecuteScript, which the document's CSP does not stop; `page_scripts` 0 turns JavaScript off, which also silences
/// the listeners `scripts` adds, so the page then posts PageEscapeKeys's message itself for a bare Esc or Ctrl+.;
/// `block_network` 1 refuses every request but the document itself.
void nt_page_configure(void *page, const uint16_t *scripts, int32_t page_scripts, int32_t block_network);
/// nt_page_start_script sets the script (or null) every later document runs at creation, before its own scripts;
/// like them it needs `page_scripts`.
void nt_page_start_script(void *page, const uint16_t *script);
/// nt_page_theme sets the theme script (or null) every later document runs at creation and again once its DOM is parsed,
/// whatever `page_scripts`, and the canvas color 0xRRGGBB under the page, 0xFFFFFFFF for WebView2's white.
void nt_page_theme(void *page, const uint16_t *script, uint32_t background);
/// nt_page_lend_ctrl_tab gives a `--ctrl-tab` page Ctrl-Tab before the session switcher (upstream #1520); otherwise the
/// shim takes every press and queues it for the switcher.
void nt_page_lend_ctrl_tab(void *page, int32_t lend);
/// nt_page_took_key is whether the browser saw `key` pressed with `mods` (1 Ctrl, 2 Alt, 4 Shift) in the last 1.5 s,
/// once: a page's own script can post a chord message, so only a press the browser saw counts.
int32_t nt_page_took_key(void *page, int32_t key, int32_t mods);
/// nt_page_web_focused is whether the page's document holds the keyboard focus and takes keys.
int32_t nt_page_web_focused(void *page);
/// nt_page_zoom shows the page at `factor`; a zoom the user makes in the page comes back as {"agtermPageZoom":factor}.
void nt_page_zoom(void *page, double factor);
/// nt_page_devtools calls DevTools protocol `method` with the JSON `params`; its JSON result, "null" on a failure,
/// arrives as a message carrying `token`.
void nt_page_devtools(void *page, const uint16_t *method, const uint16_t *params, int64_t token);
/// nt_page_execute runs `script` in the top document; its JSON result arrives as a message carrying `token`.
void nt_page_execute(void *page, const uint16_t *script, int64_t token);
/// nt_page_take_message reads the oldest message: token 0 is the top document's `chrome.webview.postMessage` JSON,
/// a negative one the address of a request for the page's served origin, any other an nt_page_execute result.
/// It returns -1 with none waiting, else the UTF-16 length, removing the message only when `capacity` holds it all;
/// each new message posts NT_PAGE_STATE.
int32_t nt_page_take_message(void *page, int64_t *token, uint16_t *out, int32_t capacity);
/// nt_page_serve_host makes requests for https://HOST/ (or none, for null) the app's to answer: each arrives as a message
/// with a negative token, answered by nt_page_respond with that token's absolute value.
void nt_page_serve_host(void *page, const uint16_t *host);
/// nt_page_served_scripts set to 0 answers every later served document with `script-src 'none'`: a page opened without
/// --js runs none of its own scripts, as on a Mac, while agterm's injected ones still run.
void nt_page_served_scripts(void *page, int32_t on);
/// nt_page_lock set to 1 lets the page load only https://HOST/ of nt_page_serve_host and data:, navigate only there, load one
/// about:srcdoc frame per document, open no window and download nothing, and drops a message from any other source.
void nt_page_lock(void *page, int32_t on);
/// nt_page_post sends `json` to the page's document as a chrome.webview message event; 0 when the page has no browser yet
/// or WebView2 refused the message.
int32_t nt_page_post(void *page, const uint16_t *json);
/// nt_page_respond answers held request `resource`: `data` as `mime` for status 200, else an empty refusal with `status`.
void nt_page_respond(void *page, int64_t resource, int32_t status, const uint16_t *mime, const uint8_t *data, int32_t length);

// nt_pick_folder shows the system folder picker over `owner`, opening in `start` when it names a folder; it returns 1
// with the chosen file-system path in `path`, and 0 on Cancel or a path longer than `capacity`.
int32_t nt_pick_folder(void *owner, const uint16_t *title, const uint16_t *start, uint16_t *path, int32_t capacity);
// nt_save_file shows the system Save dialog over `owner`, opening in folder `start` with file name `name`, and asking before
// it replaces a file; it returns 1 with the chosen path in `path`, and 0 on Cancel or a path longer than `capacity`.
int32_t nt_save_file(void *owner, const uint16_t *title, const uint16_t *start, const uint16_t *name, uint16_t *path,
                     int32_t capacity);
// nt_pick_file shows the system file picker over `owner` for an existing file, opening in folder `start`, its type list
// `kind` (`pattern`, such as `*.exe`) and All files when both are given; it returns 1 with the path in `path`, and 0 on
// Cancel or a path longer than `capacity`.
int32_t nt_pick_file(void *owner, const uint16_t *title, const uint16_t *start, const uint16_t *kind, const uint16_t *pattern,
                     uint16_t *path, int32_t capacity);
// nt_store_update asks the Store for this package's update, writing its version into `version`; with `install` it then
// downloads and installs it through the Store's own dialogs over `owner`. It blocks, so it runs on a worker thread.
// Returns -1 on failure, 0 with no update, 1 with one found, 2 once installed, 3 when the user canceled the install.
int32_t nt_store_update(void *owner, int32_t install, uint16_t *version, int32_t capacity);
// nt_open_with shows the system Open with dialog for `path` on a thread of its own, so the caller's window keeps
// working while it is up; the program picked opens the file and may become the default for its type.
void nt_open_with(const uint16_t *path);

// nt_process_snapshot calls `each` for every running process, in the Toolhelp snapshot's order, with its executable's
// file name.
typedef void (*nt_process_fn)(void *context, uint32_t pid, uint32_t parent, const uint16_t *executable);
void nt_process_snapshot(nt_process_fn each, void *context);
// nt_process_command_line returns the UTF-16 length of process `pid`'s command line, copied into `out` when `capacity`
// holds it, or -1 when it cannot be read.
int32_t nt_process_command_line(uint32_t pid, uint16_t *out, int32_t capacity);
// nt_file_holders copies up to `capacity` ids of the processes that have `path` open (the Restart Manager's list) into
// `pids`, and returns how many there are, or -1 when Windows would not say.
int32_t nt_file_holders(const uint16_t *path, uint32_t *pids, int32_t capacity);

// agterm as Windows' default terminal application (#908). nt_defterm_listen registers the class `clsid` (a "{…}" string)
// that the console host named by HKCU\Console\%%Startup DelegationConsole creates for a console program started outside a
// terminal, from a thread of its own; it returns the registration's HRESULT. Each handoff calls `callback` on a COM thread
// with handles the app then owns: `input` the terminal writes, `output` it reads, `signal` it resizes and closes the
// console through, `reference` and `server` the console host's, `client` the program, its startup title and its
// SW_* show state (-1 when none was asked).
typedef void (*nt_handoff_callback)(void *context, void *input, void *output, void *signal, void *reference, void *server,
                                    void *client, const uint16_t *title, int32_t show);
int32_t nt_defterm_listen(const uint16_t *clsid, nt_handoff_callback callback, void *context);
// nt_defterm_stop revokes the class, so the console host starts its own window again.
void nt_defterm_stop(void);
// nt_defterm_hold registers the class for a launch made for a hand-over and holds the first hand-over, its call waiting,
// until nt_defterm_answer: so the app can see whose console it is before it claims anything. It returns the UTF-16 length
// of the program's full path, copied into `image` when `capacity` holds it (0 when the path cannot be read), -1 when none
// came within `wait_ms` (the class is revoked, so a later one is turned down), -2 when the class could not be registered,
// or -3 when the hand-over asked for no window (SW_HIDE) and was turned down, the class revoked. Every hidden hand-over is
// turned down, so Windows runs the program in its own hidden console. A held call is turned down when no answer comes within 15 s.
int32_t nt_defterm_hold(const uint16_t *clsid, uint32_t wait_ms, uint16_t *image, int32_t capacity);
// nt_defterm_answer takes the held hand-over (kept for nt_defterm_listen's callback, or delivered when it is set), or turns
// it down and revokes the class, so the console host opens the program in its own window. It returns 0 when the held call
// had stopped waiting and was turned down already (the class is revoked then too), else 1.
int32_t nt_defterm_answer(int32_t take);
// nt_windows_build is the running Windows' build number (RtlGetVersion, which no manifest shims); 0 when unknown.
uint32_t nt_windows_build(void);

// UI Automation properties of a standard control's own element (IAccPropServices): nt_access_live makes `control` a live
// region (polite, or assertive), nt_access_live_changed tells assistive technology its text changed, and nt_access_name
// gives it a name other than its text (null or empty: its text again).
void nt_access_live(void *control, int32_t assertive);
void nt_access_live_changed(void *control);
void nt_access_name(void *control, const uint16_t *name);

// An answer typed for ssh's askpass (#588). nt_secret_take reads a masked edit's text into a new block sealed with
// CryptProtectMemory for this process, empties the control and wipes every plain copy; null for an empty field.
// `bytes` is the answer's UTF-8 length, `capacity` the block's. nt_secret_write writes the plain answer to a pipe through
// a scratch block it wipes; nt_secret_free wipes and frees a block.
void *nt_secret_take(void *edit, uint32_t *bytes, uint32_t *capacity);
int32_t nt_secret_write(void *pipe, const void *sealed, uint32_t bytes, uint32_t capacity);
void nt_secret_free(void *sealed, uint32_t capacity);

// The askpass pipe (#588). nt_askpass_start serves a new `\\.\pipe\agterm-askpass-<pid>-<random>` for this user, writes
// its name to `name` and returns 1, or 0 when it could not. `ask` runs on a thread of the pipe's for each question of
// the helper at `helper` (its JSON request line, and `asker`, the helper's parent by pid and creation time); agterm
// replies exactly once with one of the nt_askpass_ calls below, from any thread. `gone` runs first when the helper ended before that reply. The helper
// is matched by file, not by spelling; `refused` hears each client that is not it: the client's image path (empty when
// unread), the helper's, and why.
typedef void (*nt_askpass_fn)(void *context, void *connection, const uint8_t *request, uint32_t length, uint64_t asker);
typedef void (*nt_askpass_gone_fn)(void *context, void *connection);
typedef void (*nt_askpass_refused_fn)(void *context, const uint16_t *image, const uint16_t *helper, const uint16_t *why);
int32_t nt_askpass_start(const uint16_t *helper, nt_askpass_fn ask, nt_askpass_gone_fn gone, nt_askpass_refused_fn refused,
                         void *context, uint16_t *name, uint32_t capacity);
// nt_askpass_answer sends a sealed answer (nt_secret_take's), which stays the caller's; a null one refuses.
void nt_askpass_answer(void *connection, const void *sealed, uint32_t bytes, uint32_t capacity);
// nt_askpass_answer_text sends a plain answer: the host key's yes or no, never a secret.
void nt_askpass_answer_text(void *connection, const uint8_t *text, uint32_t length);
void nt_askpass_refuse(void *connection);
// nt_package_family writes this process's package family name and returns 1, or 0 when it runs with no package identity.
int32_t nt_package_family(uint16_t *name, uint32_t capacity);
// nt_ask_dialog_secret makes the next nt_ask_dialog's field masked (ES_PASSWORD, no initial text, nothing copied out):
// on a button other than Cancel its text is sealed into `sealed`/`bytes`/`capacity` (nt_secret_take's), null otherwise.
// nt_ask_dialog_secret_end clears the mode after that call returns.
// `name`, when given, is the field's accessible name.
// `footnote`, when given, is the card's dim footer text, which nt_ask_dialog_footnote changes while it is up.
// `alert`, when given, is a line in the destructive red under the content.
void nt_ask_dialog_secret(void **sealed, uint32_t *bytes, uint32_t *capacity, const uint16_t *name, const uint16_t *footnote,
                          const uint16_t *alert);
void nt_ask_dialog_footnote(int32_t token, const uint16_t *text);
void nt_ask_dialog_secret_end(void);

#ifdef __cplusplus
}
#endif

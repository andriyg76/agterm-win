#pragma once

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdint.h>

COLORREF nt_chrome_title_bg();
COLORREF nt_chrome_title_text();
COLORREF nt_chrome_title_glyph(int active, int disabled);
COLORREF nt_chrome_title_hover(int close);
COLORREF nt_chrome_title_pressed(int close);
COLORREF nt_chrome_client_bg();
// the cards' and Settings' surface, in the selected theme even while the title bar keeps dark
COLORREF nt_chrome_surface_bg();
COLORREF nt_frame_footer_bg();
COLORREF nt_frame_footer_highlight();
COLORREF nt_frame_footer_text();
COLORREF nt_frame_footer_dim();
COLORREF nt_frame_footer_selected();
COLORREF nt_frame_footer_sel_text();
COLORREF nt_chrome_pal_bg();
COLORREF nt_chrome_pal_border();
COLORREF nt_chrome_pal_sel();
COLORREF nt_chrome_pal_text();
COLORREF nt_chrome_pal_dim();
COLORREF nt_chrome_pal_disabled();
COLORREF nt_chrome_sb_bg();
COLORREF nt_chrome_sb_text();
COLORREF nt_chrome_sb_dim();
COLORREF nt_chrome_sb_selected();
COLORREF nt_chrome_sb_highlight();
COLORREF nt_chrome_accent();
COLORREF nt_chrome_sel_text();
int32_t nt_chrome_is_dark();
HANDLE nt_common_controls_context();
// nt_app_icon is the app icon at `size` pixels, kept for the process.
HICON nt_app_icon(int size);
// nt_find_field_create is nt_find_bar_create's field, with or without its border.
void *nt_find_field_create(void *parent, uint32_t dpi, int32_t border);
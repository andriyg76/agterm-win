## Changes

- **The dashboard looks like agterm's** (#723). It takes the whole window: the sidebar steps aside and the title bar
  shows only "Dashboard" (with the window's name, when it has one) and an exit button. Each pane is a rounded card,
  the highlighted one ringed, and its name sits in a chip on the card's bottom edge filled with the session's agent
  status color, the one the sidebar's glyph has; a blinking status pulses, an idle one takes the theme's selection
  colors. A click rings the card for a moment before entering it, and a pane its session covers with a page or a
  program shows what covers it.
- **A server window's sessions are on the dashboard** (#722). The dashboard button, Navigate ▸ Dashboard and
  `agtermctl dashboard` take the sessions of an agterm-server window, in WSL or over ssh, as they take local ones:
  each session's terminal is a card with its agent status chip, a split session gives two, and a click enters it.

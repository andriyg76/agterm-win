#!/bin/bash
# linux-desktop.sh drives the image's own terminal as the test user, through `docker exec -u agterm`:
#   terminal-start   start agterm-linux in a headless X session and wait until its control socket answers
#   terminal-stop    stop the agterm-linux this script started
#   live on|off      set Live sessions and restart agterm-linux so the mode takes effect
#   status           print whether agterm-linux runs and answers
set -u

RUN_DIR="$HOME/.cache/linux-desktop"
PID_FILE="$RUN_DIR/agterm-linux.pid"
LOG="$RUN_DIR/agterm-linux.log"
mkdir -p "$RUN_DIR"
[ -d "/run/user/$(id -u)" ] && export XDG_RUNTIME_DIR="/run/user/$(id -u)"

die() { echo "linux-desktop: $*" >&2; exit 1; }
[ "$(id -u)" != 0 ] || die "run as the test user, not root"

running() { [ -f "$PID_FILE" ] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null; }
answers() { agtermctl version >/dev/null 2>&1; }

terminal_start() {
    running && { answers && return 0; }
    # agterm-linux's own UI test environment: software GL, X11 GDK, no WebKit sandbox inside a container
    LIBGL_ALWAYS_SOFTWARE=1 GALLIUM_DRIVER=llvmpipe GDK_BACKEND=x11 GDK_SCALE=1 GDK_DPI_SCALE=1 \
    WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS=1 \
        setsid dbus-run-session -- xvfb-run -a -s "-screen 0 1440x900x24 +extension GLX" \
            sh -c 'openbox >/dev/null 2>&1 & exec agterm-linux' >"$LOG" 2>&1 </dev/null &
    echo $! >"$PID_FILE"
    for _ in $(seq 1 60); do
        answers && { echo "agterm-linux answers"; return 0; }
        running || break
        sleep 1
    done
    tail -n 40 "$LOG" >&2
    die "agterm-linux did not answer within 60 s"
}

terminal_stop() {
    running || { rm -f "$PID_FILE"; return 0; }
    local pid
    pid="$(cat "$PID_FILE")"
    # the session leader is setsid's child; its process group holds xvfb-run, Xvfb, openbox and agterm-linux
    kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid"
    for _ in $(seq 1 20); do kill -0 "$pid" 2>/dev/null || break; sleep 0.5; done
    kill -KILL -- "-$pid" 2>/dev/null || true
    rm -f "$PID_FILE"
    echo "agterm-linux stopped"
}

case "${1:-}" in
    terminal-start) terminal_start ;;
    terminal-stop) terminal_stop ;;
    live)
        mode=fresh
        case "${2:-}" in on) mode=live ;; off) mode=fresh ;; *) die "usage: live on|off" ;; esac
        terminal_start && agtermctl restore mode "$mode" && terminal_stop && terminal_start ;;
    status)
        if running && answers; then echo "running"; elif running; then echo "starting"; else echo "stopped"; fi ;;
    *) die "usage: $0 terminal-start|terminal-stop|live on|off|status" ;;
esac

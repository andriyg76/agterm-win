#!/usr/bin/env bash
# Status writer for kiro-status-detector.sh under Git Bash on agterm-win, whose hooks package installs
# agterm-agent-status.ps1 rather than the .sh: runs that script with the same arguments.
ps1="$HOME/.config/agterm/agent-status/agterm-agent-status.ps1"
[ -f "$ps1" ] || exit 1
command -v cygpath >/dev/null 2>&1 && ps1=$(cygpath -w "$ps1")
exec powershell.exe -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$ps1" "$@"

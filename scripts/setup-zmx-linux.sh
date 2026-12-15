#!/usr/bin/env bash
# linux artifacts for agterm-server under build/linux: zmx-win's musl zmx per architecture at fetch-zmx-linux.sh's
# pin, and from setup.sh's GHOSTTY_REV ghostty's zsh, fish and bash integration and its xterm-ghostty terminfo.
# --shell-integration, --zmx and --terminfo stage one part each; none needs Xcode or Zig.
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="build/linux"

# ghostty's build installs src/shell-integration verbatim, so the source at the pin is the shipped set; the Mac
# staging is not used for it because its stamp can claim a rev its files never came from.
# Fetching the full commit id pins the content by hash, as setup.sh does for the Mac build; the stamp carries
# the source with the rev, so a stamp written by another source restages.
stage_shell_integration() (
  local rev stamp stamp_file="$OUT/.shell-integration-stamp" work fetched_rev
  rev="$(sed -nE 's/^GHOSTTY_REV="([^"]+)".*/\1/p' scripts/setup.sh)"
  stamp="git $rev"
  if [[ -f "$stamp_file" && "$(cat "$stamp_file")" == "$stamp" ]]; then
    echo "linux shell integration already current"
    return 0
  fi
  work="$(mktemp -d)"
  trap 'rm -rf -- "$work"' EXIT
  git init -q "$work"
  git -C "$work" remote add origin "https://github.com/ghostty-org/ghostty"
  git -C "$work" -c http.followRedirects=false fetch -q --depth 1 origin "$rev"
  fetched_rev="$(git -C "$work" rev-parse --verify 'FETCH_HEAD^{commit}')"
  if [[ "$fetched_rev" != "$rev" ]]; then
    echo "fetched Ghostty commit $fetched_rev does not match GHOSTTY_REV $rev" >&2
    exit 1
  fi
  git -C "$work" checkout -q "$fetched_rev" -- src/shell-integration
  rm -rf "$OUT/ghostty"
  mkdir -p "$OUT/ghostty/shell-integration"
  for shell in zsh fish bash; do
    cp -R "$work/src/shell-integration/$shell" "$OUT/ghostty/shell-integration/$shell"
  done
  echo "$stamp" >"$stamp_file"
  echo "linux shell integration staged in $OUT at $rev"
)

stage_zmx() {
  scripts/fetch-zmx-linux.sh aarch64 x86_64
}

# the entry is compiled from scripts/terminfo with the host's tic, so no libghostty build is needed for it
stage_terminfo() {
  local source=scripts/terminfo/xterm-ghostty.terminfo rev work
  rev="$(sed -nE 's/^GHOSTTY_REV="([^"]+)".*/\1/p' scripts/setup.sh)"
  grep -qx "# ghostty-rev: $rev" "$source" \
    || { echo "setup-zmx-linux: $source is not from GHOSTTY_REV $rev; regenerate it as its header says" >&2; exit 2; }
  work="$(mktemp -d)"
  tic -x -o "$work" "$source"
  rm -rf "$OUT/terminfo"
  # linux ncurses looks an entry up under its first letter, and macOS tic files it under the letter's hex code
  mkdir -p "$OUT/terminfo/x" "$OUT/terminfo/g"
  cp "$(find "$work" -name xterm-ghostty)" "$OUT/terminfo/x/xterm-ghostty"
  cp "$(find "$work" -name ghostty)" "$OUT/terminfo/g/ghostty"
  rm -rf "$work"
  echo "linux terminfo staged in $OUT at $rev"
}

case "${1:-}" in
  --shell-integration) stage_shell_integration ;;
  --zmx) stage_zmx ;;
  --terminfo) stage_terminfo ;;
  "") stage_zmx; stage_shell_integration; stage_terminfo ;;
  *) echo "usage: $0 [--shell-integration | --zmx | --terminfo]" >&2; exit 2 ;;
esac

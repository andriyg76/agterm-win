#!/usr/bin/env bash
# agterm-server's zmx for each Linux architecture named (default both): zmx-win's static musl build at the pinned
# release, staged as build/linux/<arch>/zmx/{zmx,LICENSE} with build/linux/<arch>/.zmx-build-stamp. zmx-win carries
# scripts/zmx-patches as commits and tests each release build natively, so nothing is built or patched here; the
# sha256 pinned below, not the release's own zmx.sha256, is what a download must match, as fetch-zmx.ps1 does on Windows.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="1.0.1.7"
# bash 3.2, as release.sh runs it on macOS: no associative arrays
pinned_sha256() {
  case "$1" in
    x86_64) echo "ecad40fb5d5287faf6a98b39ac1d5c022c7923e32301be4b1a2d6b74dc2395f4" ;;
    aarch64) echo "6cbd0b00a8fbfe3f77755a7fe507cd8b51a6128df009837fa75a70bb35060dc8" ;;
  esac
}
RELEASE="https://github.com/andriyg76/zmx-win/releases/download/v$VERSION"

fetch() (
  local arch=$1 sha out="build/linux/$1" work
  sha="$(pinned_sha256 "$arch")"
  [[ -n "$sha" ]] || { echo "fetch-zmx-linux: no sha256 pinned for $arch in zmx-win v$VERSION" >&2; exit 2; }
  local stamp="zmx-win $VERSION $arch $sha"
  if [[ -x "$out/zmx/zmx" && -f "$out/zmx/LICENSE" && "$(cat "$out/.zmx-build-stamp" 2>/dev/null)" == "$stamp" ]]; then
    echo "linux zmx $arch already v$VERSION"
    return 0
  fi
  work="$(mktemp -d)"
  trap 'rm -rf -- "$work"' EXIT
  curl -fsSL --retry 3 -o "$work/zmx" "$RELEASE/zmx-linux-$arch"
  curl -fsSL --retry 3 -o "$work/LICENSE" "$RELEASE/LICENSE"
  local actual
  actual="$(shasum -a 256 "$work/zmx" 2>/dev/null || sha256sum "$work/zmx")"
  [[ "${actual%% *}" == "$sha" ]] \
    || { echo "fetch-zmx-linux: zmx-linux-$arch from $RELEASE is ${actual%% *}, not the pinned $sha" >&2; exit 1; }
  chmod +x "$work/zmx"
  rm -rf "$out/zmx"
  mkdir -p "$out/zmx"
  cp "$work/zmx" "$work/LICENSE" "$out/zmx/"
  echo "$stamp" >"$out/.zmx-build-stamp"
  echo "linux zmx $arch staged in $out at zmx-win v$VERSION"
)

(($#)) || set -- aarch64 x86_64
for arch; do
  case "$arch" in
    aarch64 | x86_64) fetch "$arch" ;;
    *) echo "usage: $0 [aarch64] [x86_64]" >&2; exit 2 ;;
  esac
done

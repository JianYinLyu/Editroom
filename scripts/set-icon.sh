#!/bin/bash
# Switch the app or the shared Pages/README icon without modifying either master.
set -euo pipefail
cd "$(dirname "$0")/.."
usage() { echo "Usage: $0 {app|web} {C1|C2}" >&2; exit 2; }
[[ $# == 2 ]] || usage
case "$2" in
  C1) artwork=design/icons/C1-matte.png ;;
  C2) artwork=design/icons/C2-glass.png ;;
  *) usage ;;
esac
case "$1" in
  app) exec ./scripts/make-icon.sh "$artwork" ;;
  web)
    temp=$(mktemp -d)
    trap 'rm -f "$temp/tile.png" "$temp/icon.png"; rmdir "$temp"' EXIT
    swift scripts/make-icon.swift "$artwork" "$temp/tile.png"
    sips -Z 256 "$temp/tile.png" --out "$temp/icon.png" >/dev/null
    mv "$temp/icon.png" docs/icon.png
    sed -i '' -E "s/icon[.]png[?]v=[A-Za-z0-9_-]+/icon.png?v=th1-$2/g" docs/index.html
    ;;
  *) usage ;;
esac

#!/bin/bash
set -euo pipefail
TINI_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TINI_APP="$HOME/Applications/Tini.app"
if [[ "${1:-}" == "--build" ]]; then
    shift
    bash "$TINI_ROOT/scripts/build-app.sh"
    TINI_APP="$TINI_ROOT/dist/Tini.app"
elif [[ ! -x "$TINI_APP/Contents/MacOS/Tini" ]]; then
    TINI_APP="$TINI_ROOT/dist/Tini.app"
    if [[ ! -x "$TINI_APP/Contents/MacOS/Tini" ]]; then
        bash "$TINI_ROOT/scripts/build-app.sh"
    fi
fi
if [[ "$(plutil -extract CFBundleIdentifier raw -o - "$TINI_APP/Contents/Info.plist" 2>/dev/null || true)" != "studio.tini.mac" ]]; then
    printf 'Tını paketi bulunamadı: %s\n' "$TINI_APP" >&2
    exit 1
fi
open "$TINI_APP" --args "$@"

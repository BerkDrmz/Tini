#!/bin/bash
set -euo pipefail
TINI_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TINI_SOURCE="$TINI_ROOT/dist/Tini.app"
TINI_DEST="$HOME/Applications/Tini.app"
if [[ ! -x "$TINI_SOURCE/Contents/MacOS/Tini" ]]; then
    bash "$TINI_ROOT/scripts/build-app.sh"
fi
if [[ "$(plutil -extract CFBundleIdentifier raw -o - "$TINI_SOURCE/Contents/Info.plist" 2>/dev/null || true)" != "studio.tini.mac" ]]; then
    printf 'Kaynak Tını paketi değil: %s\n' "$TINI_SOURCE" >&2
    exit 1
fi
if [[ -e "$TINI_DEST" || -L "$TINI_DEST" ]]; then
    if [[ -L "$TINI_DEST" ]] || [[ "$(plutil -extract CFBundleIdentifier raw -o - "$TINI_DEST/Contents/Info.plist" 2>/dev/null || true)" != "studio.tini.mac" ]]; then
        printf 'Mevcut hedef başka bir uygulama; değiştirilmedi: %s\n' "$TINI_DEST" >&2
        exit 1
    fi
    codesign --verify --deep --strict "$TINI_DEST"
    if /usr/bin/pgrep -f "$TINI_DEST/Contents/MacOS/Tini" >/dev/null; then
        printf 'Güncellemeden önce çalışan Tını uygulamasını kapat.\n' >&2
        exit 1
    fi
fi
mkdir -p "$HOME/Applications"
TINI_STAGE="$(mktemp -d "$HOME/Applications/.Tini-install-XXXXXX")"
TINI_BACKUP=""
cleanup() {
    local result=$?
    if [[ $result -ne 0 && -n "$TINI_BACKUP" && ! -e "$TINI_DEST" && -d "$TINI_BACKUP/Tini.app" ]]; then
        mv "$TINI_BACKUP/Tini.app" "$TINI_DEST"
    fi
    rm -rf -- "$TINI_STAGE"
    return "$result"
}
trap cleanup EXIT
ditto --norsrc --noextattr "$TINI_SOURCE" "$TINI_STAGE/Tini.app"
xattr -cr "$TINI_STAGE/Tini.app"
codesign --verify --deep --strict "$TINI_STAGE/Tini.app"
if [[ -d "$TINI_DEST" ]]; then
    TINI_BACKUP="$(mktemp -d "$HOME/Applications/.Tini-backup-XXXXXX")"
    mv "$TINI_DEST" "$TINI_BACKUP/Tini.app"
fi
mv "$TINI_STAGE/Tini.app" "$TINI_DEST"
printf 'Tını kuruldu: %s\n' "$TINI_DEST"
if [[ -n "$TINI_BACKUP" ]]; then
    printf 'Önceki Tını kopyası korundu: %s\n' "$TINI_BACKUP/Tini.app"
fi

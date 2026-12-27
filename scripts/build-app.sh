#!/bin/bash
set -euo pipefail
TINI_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$TINI_ROOT"
TINI_APP="$TINI_ROOT/dist/Tini.app"
if [[ -L "$TINI_ROOT/dist" ]]; then
    printf 'Çıktı klasörü sembolik bağlantı; değiştirilmedi: %s\n' "$TINI_ROOT/dist" >&2
    exit 1
fi
if [[ -e "$TINI_APP" || -L "$TINI_APP" ]]; then
    if [[ -L "$TINI_APP" ]] || [[ "$(plutil -extract CFBundleIdentifier raw -o - "$TINI_APP/Contents/Info.plist" 2>/dev/null || true)" != "studio.tini.mac" ]]; then
        printf 'Hedef Tını paketi değil; değiştirilmedi: %s\n' "$TINI_APP" >&2
        exit 1
    fi
fi
TINI_BUILD_DIR="${TINI_BUILD_DIR:-$TINI_ROOT/.build}"
if [[ "${1:-}" == "--component-update" ]]; then
    swift test -c release --scratch-path "$TINI_BUILD_DIR" -j 4
else
    swift build -c release --scratch-path "$TINI_BUILD_DIR" -j 4
fi
TINI_BIN="$(swift build -c release --scratch-path "$TINI_BUILD_DIR" --show-bin-path)"
for TINI_SOURCE in "$TINI_BIN/Tini" "$TINI_ROOT/Resources/Info.plist" "$TINI_ROOT/Resources/Tini.entitlements" "$TINI_ROOT/scripts/make-icon.swift"; do
    if [[ -L "$TINI_SOURCE" || ! -f "$TINI_SOURCE" ]]; then
        printf 'Kaynak normal bir dosya değil; paketlenmedi: %s\n' "$TINI_SOURCE" >&2
        exit 1
    fi
done

# Sign outside Documents: its file provider can re-add FinderInfo immediately
# after xattr cleanup, invalidating strict verification of an otherwise valid app.
TINI_STAGE="$(mktemp -d /private/tmp/tini-build.XXXXXX)"
TINI_SIGNED="$TINI_STAGE/Tini.app"
TINI_PUBLISH=""
TINI_BACKUP=""
cleanup() {
    local result=$?
    if [[ $result -ne 0 && -n "$TINI_BACKUP" && ! -e "$TINI_APP" && ! -L "$TINI_APP" && -d "$TINI_BACKUP/Tini.app" ]]; then
        mv "$TINI_BACKUP/Tini.app" "$TINI_APP"
    fi
    rm -rf -- "$TINI_STAGE"
    if [[ -n "$TINI_PUBLISH" ]]; then
        rm -rf -- "$TINI_PUBLISH"
    fi
    return "$result"
}
trap cleanup EXIT
mkdir -p "$TINI_SIGNED/Contents/MacOS" "$TINI_SIGNED/Contents/Resources"
cp -X "$TINI_BIN/Tini" "$TINI_SIGNED/Contents/MacOS/Tini"
cp -X Resources/Info.plist "$TINI_SIGNED/Contents/Info.plist"
cp -X Resources/Musixmatch.png "$TINI_SIGNED/Contents/Resources/Musixmatch.png"
cp -X Resources/Turntable.png Resources/Tonearm.png "$TINI_SIGNED/Contents/Resources/"
# Only the local package inputs are included. No settings, models, logs, or working tree metadata.
cp -X Package.resolved "$TINI_SIGNED/Contents/Resources/Components.json"
/usr/bin/zip -q -X "$TINI_SIGNED/Contents/Resources/BuildKit.zip" \
    Package.swift Package.resolved Sources/*/*.swift Tests/*/*.swift \
    scripts/build-app.sh scripts/make-icon.swift Resources/Info.plist Resources/Tini.entitlements \
    Resources/Musixmatch.png Resources/Turntable.png Resources/Tonearm.png Resources/ThirdPartyNotices.txt
{
    for component in argmax-oss-swift Yams; do
        printf '\n%s\n' "$component"
        cat "$TINI_BUILD_DIR/checkouts/$component/LICENSE"
        if [[ -f "$TINI_BUILD_DIR/checkouts/$component/NOTICES" ]]; then
            cat "$TINI_BUILD_DIR/checkouts/$component/NOTICES"
        fi
    done
} > "$TINI_SIGNED/Contents/Resources/ThirdPartyNotices.txt"
swift scripts/make-icon.swift "$TINI_SIGNED/Contents/Resources"
xattr -cr "$TINI_SIGNED"
# Yerel (ad-hoc) imzada varsayılan kimlik, her derlemede değişen kod özetidir; bu yüzden macOS
# her güncellemede Otomasyon ve Ekran Kaydı izinlerini yeniden sorar. Kimliği paket tanıtıcısına
# sabitlemek izinlerin güncellemeler arasında korunmasını sağlar. Bedeli: bu Mac'te aynı tanıtıcıyı
# taşıyan başka bir yerel derleme de aynı izinleri kullanabilir. TINI_STRICT_SIGNATURE=1 ile kapatılır.
if [[ "${TINI_STRICT_SIGNATURE:-0}" == "1" ]]; then
    codesign --force --sign - --entitlements Resources/Tini.entitlements "$TINI_SIGNED"
else
    codesign --force --sign - --entitlements Resources/Tini.entitlements --requirements '=designated => identifier "studio.tini.mac"' "$TINI_SIGNED"
fi
codesign --verify --deep --strict "$TINI_SIGNED"

# Publish a fresh copy rather than merging old bundle contents. Existing owned
# build output is retained separately; nothing outside generated paths is removed.
mkdir -p "$TINI_ROOT/dist"
TINI_PUBLISH="$(mktemp -d "$TINI_ROOT/dist/.Tini-publish.XXXXXX")"
ditto --norsrc --noextattr "$TINI_SIGNED" "$TINI_PUBLISH/Tini.app"
if [[ -e "$TINI_APP" || -L "$TINI_APP" ]]; then
    if [[ -L "$TINI_APP" ]] || [[ "$(plutil -extract CFBundleIdentifier raw -o - "$TINI_APP/Contents/Info.plist" 2>/dev/null || true)" != "studio.tini.mac" ]]; then
        printf 'Yayın hedefi değişti; değiştirilmedi: %s\n' "$TINI_APP" >&2
        exit 1
    fi
    TINI_BACKUP="$(mktemp -d "$TINI_ROOT/dist/.Tini-build-backup.XXXXXX")"
    mv "$TINI_APP" "$TINI_BACKUP/Tini.app"
fi
mv "$TINI_PUBLISH/Tini.app" "$TINI_APP"
printf '\nTını hazır: %s\n' "$TINI_APP"
printf 'İmza yerel geçici pakette doğrulandı; dist kopyası dosya sağlayıcısı nedeniyle yeniden doğrulanmadı.\n'
printf 'Kurulum betiği metaveriyi temizleyip kurulan paketin imzasını ayrıca doğrular.\n'
if [[ -n "$TINI_BACKUP" ]]; then
    printf 'Önceki geliştirme paketi korundu: %s\n' "$TINI_BACKUP/Tini.app"
fi

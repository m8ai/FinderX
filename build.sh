#!/bin/zsh
# Baut FinderX und packt es als FinderX.app.
# Signiert mit dem Zertifikat "FinderX Dev", falls vorhanden (./make-signing-identity.sh legt es an).
# Dann bleiben erteilte Ordnerzugriffe nach einem Neubau erhalten. Sonst ad-hoc.
# Aufruf: ./build.sh            -> baut nach ./build/FinderX.app
#         ./build.sh install    -> kopiert zusätzlich nach ~/Applications
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/FinderX"

APP="build/FinderX.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/FinderX"
cp Resources/Info.plist "$APP/Contents/Info.plist"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"

IDENTITY=$(security find-identity -p codesigning 2>/dev/null | awk '/"FinderX Dev"/ { print $2; exit }')
codesign --force --sign "${IDENTITY:--}" "$APP"
[[ -n "$IDENTITY" ]] && echo "Signiert mit: FinderX Dev" || echo "Signiert: ad-hoc"
echo "Fertig: $APP"

if [[ "${1:-}" == "install" ]]; then
  mkdir -p ~/Applications
  rm -rf ~/Applications/FinderX.app
  cp -R "$APP" ~/Applications/
  echo "Installiert: ~/Applications/FinderX.app"
fi

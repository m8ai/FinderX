#!/bin/zsh
# Baut FinderX und packt es als FinderX.app.
# Signiert mit dem Zertifikat "FinderX Dev", falls vorhanden (./make-signing-identity.sh legt es an).
# Dann bleiben erteilte Ordnerzugriffe nach einem Neubau erhalten. Sonst ad-hoc.
# Aufruf: ./build.sh            -> baut nach ./build/FinderX.app
#         ./build.sh install    -> kopiert zusätzlich nach /Applications
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/FinderX"

APP="build/FinderX.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/FinderX"
# Debug-Symbole entfernen: Sie enthalten die Pfade dieses Macs samt Benutzernamen.
strip -S -x "$APP/Contents/MacOS/FinderX"
if LC_ALL=C grep -qaF "$HOME" "$APP/Contents/MacOS/FinderX"; then
  echo "Abbruch: Die App enthält noch Pfade aus $HOME" >&2
  exit 1
fi
# SwiftPM trägt als SDK nur die Mindestversion ein. macOS zeichnet Fensterknöpfe und Seitenleiste dann im alten Stil.
xcrun vtool -set-build-version macos 14.0 "$(xcrun --show-sdk-version)" -replace \
  -output "$APP/Contents/MacOS/FinderX" "$APP/Contents/MacOS/FinderX"
cp Resources/Info.plist "$APP/Contents/Info.plist"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"

IDENTITY=$(security find-identity -p codesigning 2>/dev/null | awk '/"FinderX Dev"/ { print $2; exit }')
codesign --force --sign "${IDENTITY:--}" "$APP"
[[ -n "$IDENTITY" ]] && echo "Signiert mit: FinderX Dev" || echo "Signiert: ad-hoc"
echo "Fertig: $APP"

if [[ "${1:-}" == "install" ]]; then
  if [[ $'\n'"$(ps -axo comm)"$'\n' == *"/FinderX.app/Contents/MacOS/FinderX"$'\n'* ]]; then
    echo "FinderX läuft noch. Bitte beenden und erneut aufrufen." >&2
    exit 1
  fi
  # Nur eine Kopie: Zwei Kopien mit verschiedener Signatur verlieren sich gegenseitig die Ordnerzugriffe.
  rm -rf /Applications/FinderX.app ~/Applications/FinderX.app
  cp -R "$APP" /Applications/
  echo "Installiert: /Applications/FinderX.app"
fi

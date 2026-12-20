#!/bin/zsh
# Baut FinderX und packt es als FinderX.app (ad-hoc signiert, nur für den eigenen Mac).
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

codesign --force --sign - "$APP" >/dev/null
echo "Fertig: $APP"

if [[ "${1:-}" == "install" ]]; then
  mkdir -p ~/Applications
  rm -rf ~/Applications/FinderX.app
  cp -R "$APP" ~/Applications/
  echo "Installiert: ~/Applications/FinderX.app"
fi

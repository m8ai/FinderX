#!/bin/zsh
# Baut FinderX und verpackt es als DMG (App + Verknüpfung zum Programme-Ordner).
# Aufruf: ./make-dmg.sh   ->  build/FinderX-<Version>.dmg
set -euo pipefail
cd "$(dirname "$0")"

./build.sh
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
STAGE="build/dmg"
DMG="build/FinderX-$VERSION.dmg"

rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
cp -R build/FinderX.app "$STAGE/"
ln -s /Applications "$STAGE/Programme"
# hdiutil schlägt auf CI-Maschinen gelegentlich mit "Resource busy" fehl: bis zu 3 Versuche.
for attempt in 1 2 3; do
  if hdiutil create -volname "FinderX $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null; then break; fi
  [[ $attempt == 3 ]] && exit 1
  sleep 5
done
rm -rf "$STAGE"
echo "Fertig: $DMG"

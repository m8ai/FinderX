#!/bin/zsh
# Veröffentlicht die Version aus Resources/Info.plist als GitHub-Release mit hier signierter DMG.
# Ablauf: Version erhöhen, committen, pushen, Tests auf GitHub abwarten, dann ./release.sh <Hinweise.md>
# Die DMG entsteht auf diesem Mac, weil nur hier das Zertifikat "FinderX Dev" liegt: Mit gleichbleibender
# Signatur merkt sich macOS erteilte Ordnerzugriffe auch nach einem Update.
set -euo pipefail
NOTES="${1:?Aufruf: ./release.sh <Datei mit Versionshinweisen>}"
NOTES="${NOTES:A}"
cd "$(dirname "$0")"
fail() { echo "Abbruch: $1" >&2; exit 1 }

VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
TAG="v$VERSION"
COMMIT=$(git rev-parse HEAD)
[[ -s "$NOTES" ]] || fail "Versionshinweise fehlen"
[[ -z "$(git status --porcelain)" ]] || fail "es gibt nicht committete Änderungen"
[[ "$(git ls-remote origin refs/heads/main | cut -f1)" == "$COMMIT" ]] || fail "dieser Stand ist nicht auf main gepusht"
[[ -z "$(git ls-remote origin "refs/tags/$TAG")" ]] || fail "$TAG gibt es schon"
[[ "$(gh run list --workflow build.yml --commit "$COMMIT" --limit 1 --json conclusion --jq '.[0].conclusion')" == "success" ]] \
  || fail "die Tests auf GitHub sind für diesen Stand nicht erfolgreich durchgelaufen"

./make-dmg.sh
# Ohne Pipe: "grep -q" beendet sich beim ersten Treffer, und pipefail meldet dann einen Fehler.
[[ "$(codesign -d -vv build/FinderX.app 2>&1)" == *"Authority=FinderX Dev"* ]] || fail "nicht mit FinderX Dev signiert"

git tag -a "$TAG" -m "FinderX $VERSION"
git push origin "$TAG"
gh release create "$TAG" "build/FinderX-$VERSION.dmg" --verify-tag --title "FinderX $VERSION" --notes-file "$NOTES"

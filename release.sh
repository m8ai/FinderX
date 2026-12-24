#!/bin/zsh
# Veröffentlicht die Version aus Resources/Info.plist als GitHub-Release mit hier signierter DMG.
# Ablauf: Version erhöhen, committen, pushen, Tests auf GitHub abwarten, dann ./release.sh <Hinweise.md>
# Zum Schluss wird das Homebrew-Cask (Casks/finderx.rb) auf die neue Version gebracht und gepusht.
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

# Homebrew: Version und Prüfsumme im Cask nachziehen, sonst installiert brew weiter die alte Version.
SHA=$(shasum -a 256 "build/FinderX-$VERSION.dmg" | cut -d' ' -f1)
sed -i '' -E -e "s/^  version \".*\"/  version \"$VERSION\"/" -e "s/^  sha256 \".*\"/  sha256 \"$SHA\"/" Casks/finderx.rb
[[ "$(<Casks/finderx.rb)" == *"version \"$VERSION\""*"sha256 \"$SHA\""* ]] || fail "Casks/finderx.rb wurde nicht aktualisiert (Release ist veröffentlicht)"
git commit -m "Homebrew: Cask auf $VERSION" Casks/finderx.rb
git push origin HEAD:main

# FinderX

Schlanker Dateimanager für macOS im Stil des Windows-11-Explorers (Swift/AppKit, keine Abhängigkeiten).

![FinderX-Icon](Resources/AppIcon-preview.png)

## Installation

### Mit Homebrew

```bash
brew tap m8ai/finderx https://github.com/m8ai/FinderX
brew install --cask m8ai/finderx/finderx
```

Liegt FinderX schon unter „Programme“, FinderX beenden und beim Installieren `--force` ergänzen; Einstellungen und Tabs bleiben erhalten.
Aktualisieren mit `brew upgrade --cask finderx`, danach FinderX neu starten. Entfernen mit `brew uninstall --cask finderx`,
mit `--zap` auch die Einstellungen.

Beim ersten Start meldet macOS, dass die App nicht überprüft werden kann, siehe Schritt 3 unten.

### Mit der DMG

1. Die neueste `FinderX-x.y.dmg` unter [Releases](https://github.com/m8ai/FinderX/releases) herunterladen.
2. DMG öffnen und **FinderX** auf **Programme** ziehen.
3. Beim ersten Start meldet macOS, dass die App nicht überprüft werden kann (sie ist nicht von Apple notariell beglaubigt).
   Dann unter **Systemeinstellungen › Datenschutz & Sicherheit** auf **„Dennoch öffnen“** klicken.
   Alternativ im Terminal:
   ```bash
   xattr -dr com.apple.quarantine /Applications/FinderX.app
   ```

Voraussetzung: Mac mit Apple-Chip und macOS 14 oder neuer.

## Bauen

```bash
./build.sh            # baut build/FinderX.app
./build.sh install    # zusätzlich nach /Applications kopieren
./make-dmg.sh         # DMG zum Weitergeben: build/FinderX-<Version>.dmg
```

Benötigt die Xcode Command Line Tools (Swift 5.10 oder neuer).

Damit macOS nach einem Neubau nicht erneut nach Ordnerzugriff fragt, einmalig ein lokales Zertifikat anlegen
(`build.sh` benutzt es dann automatisch):

```bash
./make-signing-identity.sh
```

Tests (Dateifunktionen, Rückgängig, ZIP, Aktualisierung, Suche, Tabs, Spalten, Sitzung,
Papierkorb, Gruppieren) laufen in einem Wegwerf-Ordner
und brauchen ein installiertes Xcode:

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --scratch-path .build/tests --parallel
```

GitHub Actions führt bei jedem Push die Tests aus, baut die App und stellt die DMG als Artefakt bereit.
Ein neues Release: Version in `Resources/Info.plist` erhöhen, committen, pushen und die Tests abwarten, danach

```bash
./release.sh hinweise.md
```

Die DMG dafür wird lokal gebaut, weil nur dort das Signaturzertifikat liegt. Das Skript bringt auch das
Homebrew-Cask (`Casks/finderx.rb`) auf die neue Version.

Das App-Icon wird von `Resources/make-icon.swift` gezeichnet. Nach Änderungen neu erzeugen:

```bash
swift Resources/make-icon.swift Resources && iconutil -c icns Resources/AppIcon.iconset -o Resources/AppIcon.icns && rm -rf Resources/AppIcon.iconset
```

## Funktionen

- **Ansichten:** extra große, große und mittelgroße Symbole (mit Vorschaubildern), Liste, Details, Kacheln, Inhalt.
  Jeder Ordner merkt sich seine Ansicht; neue Ordner bekommen die zuletzt gewählte.
- **Vorschaufenster** rechts (Alt+P) mit Dateiinhalt und Eckdaten.
- **Kopieren/Verschieben** mit Fortschrittsfenster (Prozent, Restzeit, Abbrechen), auch „Kopieren nach …“ / „Verschieben nach …“.
  Beim Beenden während eines laufenden Vorgangs fragt FinderX nach: fertigstellen, abbrechen oder nicht beenden.
- **Rückgängig/Wiederholen** (Strg+Z / Strg+Y bzw. ⌘Z / ⇧⌘Z) für Umbenennen, Verschieben, Kopieren, Löschen, Neu, ZIP.
- **ZIP:** Komprimieren und „Alle extrahieren“ im Kontextmenü.
- **Seitenleiste** im Stil des Finders über die volle Fensterhöhe, mit den Abschnitten Favoriten, Angeheftet und
  Dieser Mac. Der Knopf neben den Fensterknöpfen (oder ⌥⌘S) blendet sie ein und aus.
- **Papierkorb** in der Seitenleiste: Inhalt mit ursprünglichem Ort ansehen, Dateien zurücklegen, einzeln endgültig
  löschen oder alles leeren. macOS verlangt dafür „Festplattenvollzugriff“ (Einstellungen, ⌘,).
- **Gruppieren** nach Typ, Änderungsdatum oder Größe (Sortieren › Gruppieren nach), pro Ordner gespeichert.
  Ein Klick auf die Überschrift markiert die Gruppe.
- **Namenskonflikte:** Der Dialog zeigt beide Dateien mit Vorschau, Datum und Größe und sagt, welche neuer ist.
- **Tabs** durch Ziehen umsortieren, geschlossene Tabs samt Verlauf wieder öffnen.
- **Laufwerke** in der Seitenleiste mit freiem Speicher und Auswerfen-Knopf.
- **Sitzung:** Fenster, Tabs und Ordner sind nach einem Neustart wieder da.
- **Suche:** Tippen filtert den Ordner. Enter durchsucht alle Unterordner nach Namen und, über Spotlight, nach Dateiinhalten.
- **Dateien auf Tabs ziehen:** Ablegen legt sie in den Ordner des Tabs, kurzes Verweilen wechselt zu ihm.
- **Spalten** der Detailansicht per Rechtsklick auf den Spaltenkopf wählen (auch „Erstellt“ und „Erweiterung“);
  Auswahl, Reihenfolge und Breite bleiben gespeichert.
- **Zugriffsfragen:** Geschützte Ordner (Dokumente, Downloads, Fotos …) liest FinderX nur, wenn man sie öffnet.
  Mit „Festplattenvollzugriff“ (Einstellungen, ⌘,) fragt macOS gar nicht mehr nach einzelnen Ordnern.
- **Einstellungen** (⌘,): Startordner, Verhalten beim Start und bei neuen Tabs, Dateiendungen, Suche in Inhalten.
- Ordner werden im Hintergrund geladen, Löschen läuft im Hintergrund: Die Oberfläche friert nicht ein.

## Tastenkürzel (Windows-Logik)

| Taste | Aktion |
|---|---|
| Enter / Doppelklick | Öffnen |
| F2 | Umbenennen |
| Entf (fn+⌫) | In den Papierkorb |
| Umschalt+Entf | Endgültig löschen |
| ⌫ (Backspace) | Zurück |
| Alt+← / Alt+→ / Alt+↑ | Zurück / Vorwärts / Übergeordneter Ordner |
| Strg oder ⌘ + C / X / V | Kopieren / Ausschneiden / Einfügen |
| Strg+A | Alles auswählen |
| Strg+Umschalt+N | Neuer Ordner |
| Strg+Umschalt+C | Als Pfad kopieren |
| Strg+L, Alt+D, F4 | Adressleiste bearbeiten (Tab vervollständigt) |
| Strg+F, F3 | Suchen (Tippen filtert, Enter sucht in Unterordnern) |
| F5 / Strg+R | Aktualisieren |
| Alt+Enter / ⌘I | Eigenschaften |
| Strg+T / ⌘T | Neuer Tab · Strg+W schließt · Strg+Tab wechselt |
| Strg+Umschalt+T / ⇧⌘T | Geschlossenen Tab wieder öffnen |
| ⇧⌘⌫ | Papierkorb leeren (mit Rückfrage) |
| Mittelklick / ⌘-Klick auf Ordner | In neuem Tab öffnen |
| Leertaste | Quick-Look-Vorschau |
| ⌘⇧. | Ausgeblendete Dateien ein/aus |
| ⌘1 … ⌘7 | Extra groß, groß, mittel, Liste, Details, Kacheln, Inhalt |
| Strg+Umschalt+1/2/3/5/6/7/8 | dieselben Ansichten mit Windows-Kürzeln |
| Alt+P | Vorschaufenster ein/aus |
| Strg+Z / Strg+Y | Rückgängig / Wiederholen |
| ⌘, | Einstellungen |
| Strg oder ⌘ + Mausrad | Symbole größer/kleiner |

Auf MacBook-Tastaturen brauchen F-Tasten ggf. die fn-Taste.

## Hinweise

- Releases ab 0.5.1 sind mit einem gleichbleibenden, selbst erstellten Zertifikat signiert, damit macOS erteilte Ordnerzugriffe
  auch nach einem Update behält. Bis 0.5 waren sie ad-hoc signiert: Beim Umstieg fragt macOS noch einmal.
- Schreibtisch und manche Systemdialoge bleiben beim Finder.

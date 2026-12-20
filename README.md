# FinderX

Schlanker Dateimanager für macOS im Stil des Windows-11-Explorers (Swift/AppKit, keine Abhängigkeiten).

![FinderX-Icon](Resources/AppIcon-preview.png)

## Installation

1. Die neueste `FinderX-x.y.dmg` unter [Releases](https://github.com/m8ai/FinderX/releases) herunterladen.
2. DMG öffnen und **FinderX** auf **Programme** ziehen.
3. Beim ersten Start meldet macOS, dass die App nicht überprüft werden kann (sie ist nicht von Apple notariell beglaubigt).
   Dann unter **Systemeinstellungen › Datenschutz & Sicherheit** auf **„Dennoch öffnen“** klicken.
   Alternativ im Terminal:
   ```bash
   xattr -dr com.apple.quarantine /Applications/FinderX.app
   ```

Voraussetzung: macOS 14 oder neuer.

## Bauen

```bash
./build.sh            # baut build/FinderX.app
./build.sh install    # zusätzlich nach ~/Applications kopieren
./make-dmg.sh         # DMG zum Weitergeben: build/FinderX-<Version>.dmg
```

Benötigt die Xcode Command Line Tools (Swift 5.10 oder neuer).

Das App-Icon wird von `Resources/make-icon.swift` gezeichnet. Nach Änderungen neu erzeugen:

```bash
swift Resources/make-icon.swift Resources && iconutil -c icns Resources/AppIcon.iconset -o Resources/AppIcon.icns && rm -rf Resources/AppIcon.iconset
```

## Ansichten

Details sowie mittelgroße, große und extra große Symbole (mit Vorschaubildern für Bilder, PDFs, Videos usw.).
Jeder Ordner merkt sich seine Ansicht. Ordner, die du noch nie geöffnet hast, bekommen die zuletzt gewählte.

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
| Mittelklick / ⌘-Klick auf Ordner | In neuem Tab öffnen |
| Leertaste | Quick-Look-Vorschau |
| ⌘⇧. | Ausgeblendete Dateien ein/aus |
| ⌘1 / ⌘2 / ⌘3 / ⌘4 | Extra große / große / mittelgroße Symbole / Details |
| Strg+Umschalt+1 / 2 / 3 / 6 | dasselbe mit Windows-Kürzeln |
| Strg oder ⌘ + Mausrad | Symbole größer/kleiner |

Auf MacBook-Tastaturen brauchen F-Tasten ggf. die fn-Taste.

## Hinweise

- Die App ist nur ad-hoc signiert. Nach jedem Neubau kann macOS erneut nach Zugriff auf Schreibtisch, Dokumente usw. fragen.
  Dauerhaft hilft „Festplattenvollzugriff“ unter Systemeinstellungen › Datenschutz & Sicherheit.
- Schreibtisch, Papierkorb und manche Systemdialoge bleiben beim Finder.

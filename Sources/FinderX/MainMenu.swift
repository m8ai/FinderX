import AppKit

/// Menüleiste. Aktionen ohne Ziel laufen über die Responder-Kette zum aktiven Tab.
enum MainMenu {
    static func build() -> NSMenu {
        let main = NSMenu()

        // FinderX
        let app = submenu(main, "FinderX")
        app.addItem(item("Über FinderX", #selector(AppDelegate.showAbout(_:))))
        app.addItem(.separator())
        app.addItem(item("Einstellungen …", #selector(AppDelegate.showSettings(_:)), ","))
        app.addItem(.separator())
        let services = NSMenu(title: "Dienste")
        let servicesItem = NSMenuItem(title: "Dienste", action: nil, keyEquivalent: "")
        servicesItem.submenu = services
        NSApp.servicesMenu = services
        app.addItem(servicesItem)
        app.addItem(.separator())
        app.addItem(item("FinderX ausblenden", #selector(NSApplication.hide(_:)), "h"))
        app.addItem(item("Andere ausblenden", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        app.addItem(item("Alle einblenden", #selector(NSApplication.unhideAllApplications(_:))))
        app.addItem(.separator())
        app.addItem(item("FinderX beenden", #selector(NSApplication.terminate(_:)), "q"))

        // Datei
        let file = submenu(main, "Datei")
        file.addItem(item("Neuer Tab", #selector(BrowserWindowController.newTab(_:)), "t"))
        file.addItem(item("Geschlossenen Tab wieder öffnen", #selector(AppDelegate.reopenClosedTab(_:)), "t", [.command, .shift]))
        file.addItem(item("Neues Fenster", #selector(AppDelegate.newWindow(_:)), "n"))
        file.addItem(item("Neuer Ordner", #selector(BrowserViewController.newFolder(_:)), "n", [.command, .shift]))
        file.addItem(item("Neues Textdokument", #selector(BrowserViewController.newTextFile(_:)), "n", [.command, .option]))
        file.addItem(.separator())
        file.addItem(item("Öffnen", #selector(BrowserViewController.openSelection(_:)), "o"))
        file.addItem(item("In neuem Tab öffnen", #selector(BrowserViewController.openInNewTab(_:))))
        file.addItem(item("Im Terminal öffnen", #selector(BrowserViewController.openInTerminal(_:))))
        file.addItem(item("Im Finder zeigen", #selector(BrowserViewController.revealInFinder(_:))))
        file.addItem(.separator())
        file.addItem(item("Kopieren nach …", #selector(BrowserViewController.copyTo(_:))))
        file.addItem(item("Verschieben nach …", #selector(BrowserViewController.moveTo(_:))))
        file.addItem(item("Komprimieren (ZIP)", #selector(BrowserViewController.compressSelection(_:))))
        file.addItem(item("Alle extrahieren", #selector(BrowserViewController.extractSelection(_:))))
        file.addItem(.separator())
        file.addItem(item("Teilen …", #selector(BrowserViewController.share(_:))))
        file.addItem(item("Eigenschaften", #selector(BrowserViewController.showProperties(_:)), "i"))
        file.addItem(.separator())
        file.addItem(item("Tab schließen", #selector(NSWindow.performClose(_:)), "w"))

        // Bearbeiten
        let edit = submenu(main, "Bearbeiten")
        edit.addItem(item("Widerrufen", Selector(("undo:")), "z"))
        edit.addItem(item("Wiederholen", Selector(("redo:")), "z", [.command, .shift]))
        edit.addItem(.separator())
        edit.addItem(item("Ausschneiden", #selector(NSText.cut(_:)), "x"))
        edit.addItem(item("Kopieren", #selector(NSText.copy(_:)), "c"))
        edit.addItem(item("Einfügen", #selector(NSText.paste(_:)), "v"))
        edit.addItem(item("Alles auswählen", #selector(NSText.selectAll(_:)), "a"))
        edit.addItem(.separator())
        edit.addItem(item("Umbenennen", #selector(BrowserViewController.renameSelection(_:)), fkey(NSF2FunctionKey), []))
        edit.addItem(item("In den Papierkorb legen", #selector(BrowserViewController.moveToTrash(_:)), "\u{8}"))
        edit.addItem(item("Endgültig löschen …", #selector(BrowserViewController.deletePermanently(_:)), "\u{8}", [.command, .option]))
        edit.addItem(.separator())
        edit.addItem(item("Aus dem Papierkorb zurücklegen", #selector(BrowserViewController.restoreFromTrash(_:))))
        edit.addItem(item("Papierkorb leeren …", #selector(BrowserViewController.emptyTrash(_:)), "\u{8}", [.command, .shift]))
        edit.addItem(.separator())
        edit.addItem(item("Als Pfad kopieren", #selector(BrowserViewController.copyPath(_:)), "c", [.command, .option]))

        // Ansicht
        let view = submenu(main, "Ansicht")
        for (i, mode) in ViewMode.allCases.enumerated() {
            let it = item(mode.title, #selector(BrowserViewController.setViewMode(_:)), "\(i + 1)")
            it.representedObject = mode.rawValue
            view.addItem(it)
        }
        view.addItem(.separator())
        let groups = NSMenuItem(title: "Gruppieren nach", action: nil, keyEquivalent: "")
        groups.submenu = NSMenu()
        for g in Grouping.allCases {
            let it = item(g.title, #selector(BrowserViewController.groupBy(_:)))
            it.representedObject = g.rawValue
            groups.submenu?.addItem(it)
        }
        view.addItem(groups)
        view.addItem(.separator())
        view.addItem(item("Ausgeblendete Elemente", #selector(BrowserViewController.toggleHidden(_:)), ".", [.command, .shift]))
        view.addItem(item("Dateiendungen", #selector(BrowserViewController.toggleExtensions(_:))))
        view.addItem(item("Ordnergrößen berechnen", #selector(BrowserViewController.toggleFolderSizes(_:))))
        view.addItem(item("Navigationsbereich", #selector(BrowserViewController.toggleSidebar(_:)), "s", [.command, .option]))
        view.addItem(item("Vorschaufenster", #selector(BrowserViewController.togglePreviewPane(_:)), "p", [.command, .option]))
        view.addItem(.separator())
        view.addItem(item("Vorschau (Quick Look)", #selector(BrowserViewController.quickLook(_:)), "y"))
        view.addItem(item("Aktualisieren", #selector(BrowserViewController.refresh(_:)), fkey(NSF5FunctionKey), []))
        view.addItem(.separator())
        view.addItem(item("Alle Tabs anzeigen", #selector(NSWindow.toggleTabOverview(_:)), "\\", [.command, .shift]))
        view.addItem(item("Vollbild", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]))

        // Gehe zu
        let go = submenu(main, "Gehe zu")
        go.addItem(item("Zurück", #selector(BrowserViewController.goBack(_:)), "["))
        go.addItem(item("Vorwärts", #selector(BrowserViewController.goForward(_:)), "]"))
        go.addItem(item("Übergeordneter Ordner", #selector(BrowserViewController.goUp(_:)), fkey(NSUpArrowFunctionKey)))
        go.addItem(.separator())
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        go.addItem(place("Home", home, "h"))
        go.addItem(place("Schreibtisch", home.appendingPathComponent("Desktop"), "d"))
        go.addItem(place("Dokumente", home.appendingPathComponent("Documents"), "o"))
        go.addItem(place("Downloads", home.appendingPathComponent("Downloads"), "l", [.command, .option]))
        go.addItem(place("Programme", URL(fileURLWithPath: "/Applications"), "a"))
        go.addItem(place("Papierkorb", Trash.home, ""))
        go.addItem(.separator())
        go.addItem(item("Gehe zu Ordner …", #selector(BrowserViewController.focusAddressBar(_:)), "g", [.command, .shift]))
        go.addItem(item("Suchen", #selector(BrowserViewController.focusSearch(_:)), "f"))

        // Fenster
        let window = submenu(main, "Fenster")
        window.addItem(item("Minimieren", #selector(NSWindow.performMiniaturize(_:)), "m"))
        window.addItem(item("Zoomen", #selector(NSWindow.performZoom(_:))))
        window.addItem(.separator())
        window.addItem(item("Nächster Tab", #selector(NSWindow.selectNextTab(_:)), "\t", [.control]))
        window.addItem(item("Vorheriger Tab", #selector(NSWindow.selectPreviousTab(_:)), "\t", [.control, .shift]))
        window.addItem(.separator())
        window.addItem(item("Alle nach vorne bringen", #selector(NSApplication.arrangeInFront(_:))))
        NSApp.windowsMenu = window

        return main
    }

    private static func submenu(_ main: NSMenu, _ title: String) -> NSMenu {
        let menu = NSMenu(title: title)
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        main.addItem(item)
        return menu
    }

    static func item(_ title: String, _ action: Selector?, _ key: String = "",
                     _ mods: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = key.isEmpty ? [] : mods
        return item
    }

    private static func place(_ title: String, _ url: URL, _ key: String,
                              _ mods: NSEvent.ModifierFlags = [.command, .shift]) -> NSMenuItem {
        let item = self.item(title, #selector(BrowserViewController.goToPlace(_:)), key, mods)
        item.representedObject = url
        return item
    }

    private static func fkey(_ code: Int) -> String {
        String(Character(UnicodeScalar(UInt16(code))!))
    }
}

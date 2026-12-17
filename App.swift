// Uygulama: pencereleri tutar, dosyaların hangi pencerede açılacağına karar verir, menüyü kurar.

import Cocoa
import UniformTypeIdentifiers

var sade: AppDelegate { NSApp.delegate as! AppDelegate }

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
    var players: [PlayerWindow] = []

    /// Açıksa her dosya kendi penceresinde açılır; kapalıysa öndeki pencerede, liste olarak.
    var separate: Bool {
        get { UserDefaults.standard.bool(forKey: "separateWindows") }
        set { UserDefaults.standard.set(newValue, forKey: "separateWindows") }
    }

    func player(of w: NSWindow?) -> PlayerWindow? { w.flatMap { w in players.first { $0.window === w } } }
    var active: PlayerWindow? {
        player(of: NSApp.keyWindow) ?? player(of: NSApp.mainWindow)
            ?? NSApp.orderedWindows.lazy.compactMap { self.player(of: $0) }.first ?? players.last
    }

    func applicationWillFinishLaunching(_ n: Notification) {
        Converter.clearCache()      // çökmeden kalan geçici dosyalar
        buildMenu()
        newPlayer()
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in self?.player(of: e.window)?.handleKey(e) == true ? nil : e }
        NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .leftMouseDragged, .rightMouseDown, .scrollWheel]) { [weak self] e in
            self?.player(of: e.window)?.handleMouse(e) == true ? nil : e
        }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        active?.bringForward()
        NSApp.activate(ignoringOtherApps: true)
    }

    func application(_ app: NSApplication, open urls: [URL]) { open(urls) }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ n: Notification) {
        active?.saveVolume()
        players.forEach { $0.savePosition(); $0.converter?.discard() }
        Converter.clearCache()
    }

    // MARK: Pencereler

    @discardableResult func newPlayer() -> PlayerWindow {
        let before = active
        before?.saveVolume()        // yeni pencere aynı ses düzeyiyle başlar
        let p = PlayerWindow()
        if let f = before?.window.frame { p.window.setFrameOrigin(NSPoint(x: f.midX - p.window.frame.width / 2 + 30, y: f.midY - p.window.frame.height / 2 - 30)) }
        players.append(p)
        return p
    }

    func closed(_ p: PlayerWindow) {
        DispatchQueue.main.async { self.players.removeAll { $0 === p } }     // kapanma bitmeden bellekten silinmesin
    }

    func open(_ urls: [URL], separate force: Bool? = nil) {
        let isSub = { (u: URL) in subtitleExts.contains(u.pathExtension.lowercased()) }
        let units = urls.filter { !isSub($0) && expand([$0]).contains { mediaExts.contains($0.pathExtension.lowercased()) } }
        var apart = force ?? separate
        if apart, units.count > 8 {
            let a = NSAlert()
            a.messageText = "\(units.count) pencere açılsın mı?"
            a.informativeText = "Aynı anda bu kadar video oynatmak Mac'i yorar. İstersen hepsini tek pencerede liste olarak açabilirsin."
            a.addButton(withTitle: "Tek listede aç")
            a.addButton(withTitle: "Ayrı pencerelerde aç")
            apart = a.runModal() == .alertSecondButtonReturn
        }
        guard apart, !units.isEmpty else {
            let p = active ?? newPlayer()
            p.bringForward()
            p.open(urls, append: false)
            return
        }
        for u in units {
            if let p = players.first(where: { $0.current == u }) { p.bringForward(); continue }      // zaten açık
            let p = players.first { $0.current == nil } ?? newPlayer()
            p.bringForward()
            p.open(units.count == 1 ? [u] + urls.filter(isSub) : [u], append: false, siblings: false)
        }
    }

    // MARK: Menü

    func pick(separate force: Bool?) {
        if let u = PlayerWindow.chooseMedia() { open(u, separate: force) }
    }
    @objc func openPanel() { pick(separate: nil) }
    @objc func openInNewWindow() { pick(separate: true) }
    @objc func toggleSeparate() { separate.toggle() }
    @objc func openRecent(_ m: NSMenuItem) { if let u = m.representedObject as? URL { open([u]) } }
    @objc func clearRecents() { NSDocumentController.shared.clearRecentDocuments(nil) }

    func validateMenuItem(_ m: NSMenuItem) -> Bool {
        if m.action == #selector(toggleSeparate) { m.state = separate ? .on : .off }
        return true
    }

    /// Hedefi boş öğeler öndeki pencerenin PlayerWindow'una gider (pencerenin delegesi olduğu için).
    func menuNeedsUpdate(_ m: NSMenu) {
        guard m.title == "Son Açılanlar" else {
            if let p = active { p.fill(m) } else { m.removeAllItems(); m.addItem(item("Yok", nil)) }
            return
        }
        m.removeAllItems()
        for u in NSDocumentController.shared.recentDocumentURLs {
            let i = item(u.lastPathComponent, #selector(openRecent(_:)))
            i.representedObject = u
            m.addItem(i)
        }
        if m.items.isEmpty { m.addItem(item("Yok", nil)) } else { m.addItem(.separator()); m.addItem(item("Listeyi temizle", #selector(clearRecents))) }
    }

    func buildMenu() {
        typealias P = PlayerWindow
        let main = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) {
            let top = NSMenuItem(), m = NSMenu(title: title)
            items.forEach(m.addItem)
            top.submenu = m
            main.addItem(top)
        }
        menu("Sade", [item("Sade'yi Gizle", #selector(NSApplication.hide(_:)), "h"), .separator(),
                      item("Çık", #selector(NSApplication.terminate(_:)), "q")])
        menu("Dosya", [item("Aç…", #selector(openPanel), "o"), item("Yeni pencerede aç…", #selector(openInNewWindow), "o", [.command, .option]),
                       sub("Son Açılanlar", by: self), item("Listeye ekle…", #selector(P.addPanel), "o", [.command, .shift]),
                       .separator(), item("Dosyaları ayrı pencerelerde aç", #selector(toggleSeparate)),
                       .separator(), item("Kapat", #selector(NSWindow.performClose(_:)), "w")])
        menu("Oynatma", [item("Sonraki", #selector(P.nextItem), "\u{F703}"), item("Önceki", #selector(P.prevItem), "\u{F702}"), .separator(),
                         speedMenu(), loopMenu(), sub("Bölümler", by: self), item("Zamana git…", #selector(P.goToTime), "j"), .separator(),
                         item("Sonraki kare (.)", #selector(P.stepForward)), item("Önceki kare (,)", #selector(P.stepBack))])
        menu("Ses", [sub("Ses parçası", by: self)])
        menu("Altyazılar", [sub("Altyazı", by: self), .separator(), item("Altyazı yükle…", #selector(P.subtitlePanel), "t"),
                            item("Daha büyük", #selector(P.subBigger), "+"), item("Daha küçük", #selector(P.subSmaller), "-")])
        menu("Görünüm", [item("Oynatma listesi", #selector(P.toggleList), "l"), item("Her zaman üstte", #selector(P.toggleFloat), "t", [.command, .option]),
                         .separator(), item("90° döndür", #selector(P.rotate), "r"), item("Aynala", #selector(P.mirror)), item("Ekranı doldur", #selector(P.toggleFill)),
                         item("Ekran görüntüsü", #selector(P.screenshot), "s"), .separator(),
                         item("Tam ekran", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])])
        menu("Pencere", [item("Simge durumuna küçült", #selector(NSWindow.performMiniaturize(_:)), "m"), item("Tümünü öne getir", #selector(NSApplication.arrangeInFront(_:)))])
        NSApp.windowsMenu = main.items.last?.submenu
        NSApp.mainMenu = main
    }
}

// MARK: - Menü yardımcıları

func item(_ t: String, _ a: Selector?, _ k: String = "", _ mods: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
    let i = NSMenuItem(title: t, action: a, keyEquivalent: k)
    i.keyEquivalentModifierMask = mods
    i.tag = tag
    return i
}

/// `by` verilirse içi, menü açılınca doldurulur.
func sub(_ t: String, _ items: [NSMenuItem] = [], by d: NSMenuDelegate? = nil) -> NSMenuItem {
    let i = NSMenuItem(title: t, action: nil, keyEquivalent: ""), m = NSMenu(title: t)
    items.forEach(m.addItem)
    m.delegate = d
    i.submenu = m
    return i
}

func speedMenu() -> NSMenuItem {
    sub("Hız", [50, 75, 100, 125, 150, 175, 200, 300].map { item("\(Double($0) / 100)×", #selector(PlayerWindow.speedItem(_:)), tag: $0) })
}
func loopMenu() -> NSMenuItem {
    sub("Tekrar", [item("Bu video", #selector(PlayerWindow.setLoop(_:)), tag: 1), item("Liste", #selector(PlayerWindow.setLoop(_:)), tag: 2),
                   .separator(), item("A-B tekrarı (R)", #selector(PlayerWindow.abLoop))])
}

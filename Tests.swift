// Uygulamanın kendi içindeki testler (main.swift'teki --selftest, --formats… seçenekleri).

import Cocoa
import AVKit
import AVFoundation

func selftest(_ path: String, _ d: PlayerWindow) {
    var bad = 0
    func check(_ name: String, _ ok: Bool, _ note: String = "") { print((ok ? "✓ " : "✗ ") + name + (note.isEmpty ? "" : "  [\(note)]")); if !ok { bad += 1 } }

    let srt = "1\r\n00:00:01,000 --> 00:00:03,500\r\n<i>Şöyle</i> böyle\r\n\r\n2\r\n00:01:00,000 --> 00:01:02,000\r\nİki\r\nsatır\r\n"
    let cues = parseSubtitles(srt)
    check("SRT okuma", cues.count == 2 && cues[0].text == "Şöyle böyle" && cues[1].start == 60 && cues[1].text == "İki\nsatır")
    check("SRT zamanlama", cueText(cues, at: 2) == "Şöyle böyle" && cueText(cues, at: 4).isEmpty && cueText(cues, at: 61) == "İki\nsatır")
    check("VTT kısa zaman", parseSubtitles("WEBVTT\n\n00:01.000 --> 00:02.000 align:start\nx").first?.start == 1)
    check("Windows-1254", decodeText("şığ".data(using: .windowsCP1254)!) == "şığ")

    let url = URL(fileURLWithPath: path)
    func after(_ s: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: f) }
    Resume.set(url, nil)
    d.player.isMuted = true
    d.open([url, url], append: false)
    after(4) {
        let t = d.player.currentTime().seconds
        check("Oynuyor", t > 1.5, String(format: "%.1f sn", t))
        check("İki öğelik liste", d.playlist.count == 2 && !d.listScroll.isHidden)
        d.setSpeed(2); check("Hız 2×", d.player.rate == 2); d.setSpeed(1)
        d.player.seek(to: CMTime(seconds: 15, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        after(1) {
            d.savePosition()
            check("Konum kaydı", (Resume.get(url) ?? 0) >= 14.5)
            d.play(1)
            after(2) {
                check("Kaldığı yerden devam", d.player.currentTime().seconds >= 15, String(format: "%.1f sn", d.player.currentTime().seconds))
                weak let old = d.player.currentItem
                d.unload()
                after(1.5) {
                    check("Kapanan video bellekten silindi", old == nil)
                    Resume.set(url, nil)
                    print(bad == 0 ? "HEPSİ GEÇTİ" : "\(bad) HATA")
                    exit(bad == 0 ? 0 : 1)
                }
            }
        }
    }
}

/// Her dosyayı sırayla açar: oynuyor mu, ne kadar sürede başladı, geçici dosya silindi mi?
func formatTest(_ paths: [String], _ d: PlayerWindow, _ bad: Int = 0) {
    guard let p = paths.first else { print(bad == 0 ? "HEPSİ GEÇTİ" : "\(bad) HATA"); exit(bad == 0 ? 0 : 1) }
    let url = URL(fileURLWithPath: p), began = Date()
    d.player.isMuted = true
    d.open([url], append: false)
    var startup = -1.0
    Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { t in
        if startup < 0, d.player.currentTime().seconds > 0.1 { startup = Date().timeIntervalSince(began) }
        guard d.player.currentTime().seconds > 2 || Date().timeIntervalSince(began) > 40 else { return }
        t.invalidate()
        let item = d.player.currentItem
        let size = item?.presentationSize ?? .zero
        let subs = item?.tracks.filter { $0.assetTrack?.mediaType == .subtitle || $0.assetTrack?.mediaType == .text }.count ?? 0
        let audio = item?.tracks.filter { $0.assetTrack?.mediaType == .audio }.count ?? 0
        let ok = d.player.currentTime().seconds > 2 && size.width > 0 && audio > 0
        d.unload()
        let left = (try? FileManager.default.contentsOfDirectory(atPath: Converter.cacheDir.path))?.count ?? 0
        print("\(ok && left == 0 ? "✓" : "✗") \(url.lastPathComponent)  \(Int(size.width))x\(Int(size.height)) ses=\(audio) altyazı=\(subs) başlama=\(String(format: "%.1f", startup)) sn kalan geçici=\(left)")
        Resume.set(url, nil)
        formatTest(Array(paths.dropFirst()), d, bad + (ok && left == 0 ? 0 : 1))
    }
}

/// Parça seçimi, altyazı, tekrar, döndürme, ekran görüntüsü. `mkv`: iki ses + gömülü Türkçe altyazı + bölüm; `mp4`: yanında aynı adlı srt.
@MainActor func extrasTest(_ mkv: String, _ mp4: String, _ d: PlayerWindow) async {
    var bad = 0
    func check(_ name: String, _ ok: Bool, _ note: String = "") { print((ok ? "✓ " : "✗ ") + name + (note.isEmpty ? "" : "  [\(note)]")); if !ok { bad += 1 } }
    func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
    let a = URL(fileURLWithPath: mkv), b = URL(fileURLWithPath: mp4)
    Resume.set(a, nil); Resume.set(b, nil)
    d.player.isMuted = true
    check("Zaman okuma", parseClock("1:30") == 90 && parseClock("1:02:03") == 3723 && parseClock("x") == nil && parseClock("") == nil)

    d.open([a], append: false)
    await wait(4)
    check("Klasördeki videolar listede", d.playlist.count >= 2 && d.current == a && d.listScroll.isHidden, "\(d.playlist.count)")
    check("İki ses parçası", d.audible?.options.count == 2, d.audible?.options.map(\.displayName).joined(separator: ", ") ?? "yok")
    check("Gömülü Türkçe altyazı açıldı", d.selected(d.legible)?.extendedLanguageTag?.hasPrefix("tr") == true)
    check("Bölümler", d.chapters.count == 2, d.chapters.map { "\(clock($0.0)) \($0.1)" }.joined(separator: ", "))
    let was = d.selected(d.audible); d.cycleAudio(); await wait(0.5)
    check("Ses değişti", d.selected(d.audible) != was)
    d.subtitlesOff(); await wait(0.3)
    check("Altyazı kapandı", d.selected(d.legible) == nil)
    d.seek(to: 20); await wait(0.5); d.abLoop(); await wait(1); d.abLoop()
    let end = d.player.currentTime().seconds
    var top = 0.0
    for _ in 0..<15 { await wait(0.2); top = max(top, d.player.currentTime().seconds) }
    check("A-B tekrarı", d.abObserver != nil && top < max(end, 21.5) + 0.4 && top > 20, String(format: "en ileri %.1f", top)); d.abLoop()
    let f = d.window.frame.size
    d.rotate(); await wait(1.5)
    let r = d.window.frame.size
    check("Döndürme pencereyi de çevirdi", f.width > f.height && r.height > r.width && d.player.currentItem?.status == .readyToPlay, "\(f) → \(r)")
    for _ in 0..<3 { d.rotate(); await wait(0.3) }
    await wait(0.5)
    check("Normale dönünce ek işlem yok", d.player.currentItem?.videoComposition == nil)
    let dir = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0].appendingPathComponent("Sade")
    let had = Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
    d.screenshot(); await wait(2)
    let new = Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).subtracting(had)
    check("Ekran görüntüsü", new.count == 1, new.first ?? "yok")
    new.forEach { try? FileManager.default.removeItem(at: dir.appendingPathComponent($0)) }
    if had.isEmpty { rmdir(dir.path) }
    d.player.pause(); await wait(0.3); var ts = [d.player.currentTime().seconds]
    for _ in 0..<4 { d.step(1); await wait(0.4); ts.append(d.player.currentTime().seconds) }
    d.step(-1); await wait(0.4); ts.append(d.player.currentTime().seconds)
    print(ts.map { String(format: "%.3f", $0) })
    let dt = ts[2] - ts[1]
    check("Kare ilerletme", dt > 0 && dt < 0.1, String(format: "%.3f sn", dt))

    d.open([b], append: false); await wait(3)
    check("Dış altyazı görünüyor", !d.subBox.isHidden && d.subLabel.stringValue.contains("ğüşiöç"))
    func holds() -> Bool {
        let p = Process(), o = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset"); p.arguments = ["-g", "assertions"]; p.standardOutput = o
        try? p.run()
        let t = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return t.split(separator: "\n").contains { $0.contains("pid \(getpid())(") && $0.contains("PreventUserIdleDisplaySleep") }
    }
    check("Pencere görünmüyorken tutulmuyor", d.window.occlusionState.contains(.visible) || !holds())
    let oldFrame = d.window.frame, oldBehavior = d.window.collectionBehavior      // köşede küçük ve üstte: gerçekten görünür olsun
    d.window.level = .floating
    d.window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    d.window.setFrame(NSRect(x: 20, y: 20, width: 320, height: 180), display: true)
    d.window.orderFrontRegardless(); await wait(1.5)
    for _ in 0..<6 where !d.window.occlusionState.contains(.visible) { await wait(0.5) }
    print("    üstte mi:", d.window.level.rawValue, "ekranda:", d.window.isVisible, "bu alanda:", d.window.isOnActiveSpace, "görünürlük:", d.window.occlusionState.rawValue, "uygulama:", NSApp.occlusionState.rawValue, NSApp.isActive, NSApp.isHidden, d.window.frame, "görüntü kapalı:", d.videoOff)
    check("Oynarken ekran açık tutuluyor", holds(), "pencere görünür: \(d.window.occlusionState.contains(.visible))")
    d.player.pause(); await wait(0.5); check("Duraklatınca bırakılıyor", !holds())
    d.player.play(); await wait(0.5); check("Devam edince yine açık", holds())
    d.window.level = .normal; d.window.collectionBehavior = oldBehavior; d.window.setFrame(oldFrame, display: true); await wait(0.5)
    d.shiftSubs(30); check("Altyazı gecikmesi", d.subBox.isHidden); d.shiftSubs(-30); check("Gecikme geri alındı", !d.subBox.isHidden)
    d.showTitlebar(); await wait(0.5)
    check("Altyazı düğmelerin üstüne çıkıyor", d.subBottom.constant < -100)
    if let root = d.window.contentView {            // görüntünün her noktasında hangi sınıf yakalıyor?
        var hits: [String: Int] = [:]
        for y in stride(from: 5.0, to: root.bounds.height, by: 12) { for x in stride(from: 5.0, to: root.bounds.width, by: 12) {
            var v = root.hitTest(NSPoint(x: x, y: y)), names: [String] = []
            while let n = v, n !== d.playerView { names.append(n.className); v = n.superview }
            hits[names.joined(separator: " < "), default: 0] += 1
        } }
        hits.sorted { $0.value > $1.value }.prefix(12).forEach { print("   ", $0.value, $0.key) }
    }
    d.loop = .one; d.seek(to: 59); await wait(3)
    check("Bu videoyu tekrarla", d.current == b && d.player.currentTime().seconds < 5, String(format: "%.1f", d.player.currentTime().seconds))
    d.seek(to: 10); d.seek(by: 5); d.seek(by: 5); d.seek(by: 5); await wait(1)
    check("Art arda atlama birikiyor", d.player.currentTime().seconds >= 25, String(format: "%.1f", d.player.currentTime().seconds))
    d.unload(); await wait(0.5); check("Video kapanınca bırakılıyor", !holds())
    Resume.set(a, nil); Resume.set(b, nil)
    print(bad == 0 ? "HEPSİ GEÇTİ" : "\(bad) HATA")
    exit(bad == 0 ? 0 : 1)
}

/// Görüntü katmanının gerçek boyutu: videonun oranından sapıyorsa görüntü eziliyordur.
func videoLayers(_ l: CALayer) -> [CGSize] { (l.className == "FigVideoLayer" ? [l.frame.size] : []) + (l.sublayers ?? []).flatMap(videoLayers) }
func layerReport(_ d: PlayerWindow) -> String {
    "pencere \(d.window.frame.size) video \(d.videoSize) sunum \(d.player.currentItem?.presentationSize ?? .zero) alan \(d.playerView.videoBounds.size) katman \(d.playerView.layer.map(videoLayers) ?? []) kapalı \(d.videoOff) görünür \(d.window.occlusionState.contains(.visible)) ses \((d.player.currentItem?.tracks ?? []).filter { $0.isEnabled && $0.assetTrack?.mediaType == .audio }.count) hız \(d.player.rate) t \(Int(d.player.currentTime().seconds))"
}

/// Sesleri birbirinin alternatifi olarak işaretlenmemiş dosya: aynı anda yalnızca biri açık olmalı.
@MainActor func looseTest(_ path: String, _ d: PlayerWindow) async {
    func on(_ t: AVMediaType) -> [CMPersistentTrackID] { (d.player.currentItem?.tracks ?? []).filter { $0.isEnabled && $0.assetTrack?.mediaType == t }.compactMap { $0.assetTrack?.trackID } }
    func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
    let keep = Resume.get(URL(fileURLWithPath: path))
    d.player.isMuted = true
    d.open([URL(fileURLWithPath: path)], append: false)
    var most = 0                    // oynamaya başladığı andan itibaren aynı anda açık olan en çok ses
    for _ in 0..<60 { await wait(0.05); if d.player.rate > 0 { most = max(most, on(.audio).count) } }
    print("sesler:", d.looseAudio.map(\.name), "altyazılar:", d.looseSubs.map(\.name))
    print("açık ses:", on(.audio), "oynarken en çok:", most, "altyazı:", d.subName, d.cues.count, "satır, ilki:", d.cues.first.map { "\($0.start)–\($0.end) \($0.text)" } ?? "-")
    let subs = d.cues.count
    print("pencere", d.window.frame.size, "video", d.videoSize, "görüntü alanı", d.playerView.videoBounds, "görünüm", d.playerView.bounds.size)
    for c in d.cues.prefix(3) + d.cues.suffix(2) { print("  ", c.start, c.end, c.text.replacingOccurrences(of: "\n", with: " / ")) }
    let a = on(.audio); d.cycleAudio(); await wait(1); let b = on(.audio)
    print("değiştirince:", b); d.subtitlesOff(); await wait(0.5); print("altyazı kapatınca:", d.cues.count)
    let ok = most == 1 && a.count == 1 && b.count == 1 && a != b && subs > 0 && d.cues.isEmpty && on(.subtitle).isEmpty && d.player.currentTime().seconds > 1
    d.unload(); Resume.set(URL(fileURLWithPath: path), keep)
    print(ok ? "HEPSİ GEÇTİ" : "HATA"); exit(ok ? 0 : 1)
}

/// Ayrı pencereler: iki dosya iki pencerede oynuyor mu, kapanan bellekten siliniyor mu, seçenek kapalıyken tek pencere mi?
@MainActor func windowsTest(_ a: String, _ b: String, _ app: AppDelegate) async {
    var bad = 0
    func check(_ name: String, _ ok: Bool, _ note: String = "") { print((ok ? "✓ " : "✗ ") + name + (note.isEmpty ? "" : "  [\(note)]")); if !ok { bad += 1 } }
    func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
    let u = URL(fileURLWithPath: a), v = URL(fileURLWithPath: b)
    Resume.set(u, nil); Resume.set(v, nil)
    app.players[0].player.isMuted = true
    app.open([u, v], separate: true)
    app.players.forEach { $0.player.isMuted = true }
    await wait(4)
    check("İki dosya iki pencere", app.players.count == 2 && app.players.map(\.current) == [u, v])
    guard app.players.count == 2 else { exit(1) }
    check("İkisi de oynuyor", app.players.allSatisfy { $0.player.currentTime().seconds > 1 })
    check("Listeler karışmıyor", app.players.allSatisfy { $0.playlist.count == 1 })
    check("Pencereler üst üste binmiyor", app.players[0].window.frame.origin != app.players[1].window.frame.origin)
    app.open([u], separate: true)
    check("Açık dosya ikinci kez açılmıyor", app.players.count == 2)
    let first = app.players[0]
    app.players[1].bringForward()
    check("Menü öndeki pencereye gidiyor", !NSApp.isActive || NSApp.target(forAction: #selector(PlayerWindow.toggleList)) as? PlayerWindow === app.players[1], "uygulama önde: \(NSApp.isActive)")
    weak var gone = app.players[1], goneItem = app.players[1].player.currentItem
    app.players[1].window.close()
    let t = first.player.currentTime().seconds
    await wait(3)
    check("Kapanan pencere bellekten silindi", app.players.count == 1 && gone == nil && goneItem == nil, "pencere: \(gone == nil), video: \(goneItem == nil)")
    check("Öteki oynamayı sürdürüyor", first.player.currentTime().seconds > t + 1)
    app.open([v], separate: false); await wait(2)
    check("Seçenek kapalıyken tek pencere", app.players.count == 1 && first.current == v)
    first.unload(); Resume.set(u, nil); Resume.set(v, nil)
    print(bad == 0 ? "HEPSİ GEÇTİ" : "\(bad) HATA")
    exit(bad == 0 ? 0 : 1)
}

/// Liste düğmesi: pencere hiç ekrana gelmeden denenir.
func listButtonTest(_ path: String, _ out: String) {
    let d = delegate.newPlayer()
    var bad = 0
    func check(_ name: String, _ ok: Bool, _ note: String = "") { print((ok ? "✓ " : "✗ ") + name + "  " + note); if !ok { bad += 1 } }
    func wait(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    let b = d.listButton, url = URL(fileURLWithPath: path)
    check("Boşken düğme gizli", b.isHidden)
    d.player.isMuted = true
    d.open([url], append: false, siblings: false)
    wait(3.5)
    d.window.layoutIfNeeded()
    check("İlk açılışta kendiliğinden kayboldu", b.alphaValue == 0)
    let root = d.window.contentView!
    func shot(_ name: String) {
        d.window.layoutIfNeeded()
        guard let r = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { return }
        root.cacheDisplay(in: root.bounds, to: r)
        try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out + name))
    }
    func dump(_ v: NSView, _ n: Int) {
        let f = v.convert(v.bounds, to: root)
        if n < 9 { print(String(repeating: " ", count: n) + v.className, f, v.isHidden ? "gizli" : "") }
        v.subviews.forEach { dump($0, n + 1) }
    }
    // Apple'ın düğmeleri ancak pencere sıradayken kuruluyor: tamamen saydam ve tıklanamaz halde en arkaya koy
    d.window.alphaValue = 0
    d.window.ignoresMouseEvents = true
    d.window.collectionBehavior = [.stationary, .ignoresCycle]
    d.window.orderBack(nil)
    wait(0.5)
    if let e = NSEvent.mouseEvent(with: .mouseMoved, location: NSPoint(x: 600, y: 300), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: d.window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) {
        var v = root.hitTest(NSPoint(x: 600, y: 300))
        while let x = v { x.mouseMoved(with: e); v = x === d.playerView ? nil : x.superview }
    }
    wait(0.7)
    dump(d.playerView, 0)
    check("Video açılınca düğme var", !b.isHidden && d.player.currentItem != nil, "\(b.frame)")
    check("Tıklama düğmeye gidiyor", root.hitTest(NSPoint(x: b.frame.midX, y: b.frame.midY)) === b)
    d.showTitlebar(); wait(2.6)
    check("Fare durunca kayboldu", b.alphaValue == 0)
    d.showTitlebar(); wait(0.5)
    check("Fare oynayınca çıktı", b.alphaValue == 1)
    shot("kapali.png")
    let w = d.window.frame.width
    b.performClick(nil); wait(0.3)
    d.window.layoutIfNeeded()
    check("Tıklayınca liste açıldı", !d.listScroll.isHidden && d.window.frame.width > w)
    check("Düğme videonun üstünde kaldı", b.frame.maxX <= d.listScroll.frame.minX, "\(b.frame) liste \(d.listScroll.frame)")
    shot("acik.png")
    b.performClick(nil); wait(0.3)
    check("Tekrar tıklayınca kapandı", d.listScroll.isHidden && d.window.frame.width == w)
    check("Pencere hep saydamdı", d.window.alphaValue == 0)
    print(bad == 0 ? "TAMAM" : "\(bad) HATA")
    exit(bad == 0 ? 0 : 1)
}

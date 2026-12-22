// Ekran yazısı, fare, ses/altyazı/bölüm seçimi, tekrar, döndürme, ekran görüntüsü, son açılanlar.
// Hiçbiri boşta iş yapmaz: sürekli çalışan zamanlayıcı yok.

import Cocoa
import AVKit
import AVFoundation
import CoreMedia

func clock(_ s: Double) -> String {
    guard s.isFinite else { return "--:--" }
    let t = Int(max(0, s))
    return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%02d:%02d", t / 60, t % 60)
}

/// "90", "1:30" ya da "1:02:03" → saniye
func parseClock(_ s: String) -> Double? {
    let p = s.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false).map { Double($0) }
    guard (1...3).contains(p.count), !p.contains(where: { $0 == nil || $0! < 0 }) else { return nil }
    return p.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
}

/// Bazı mp4'lerde dublaj ve orijinal ses birbirinin alternatifi olarak işaretlenmez, ikisi de "açık" gelir;
/// Apple da hepsini aynı anda çalar. Bu dosyalarda tek parçayı biz açık tutarız.
struct LooseTrack { let id: CMPersistentTrackID; let name: String; let tag: String; let on: Bool }

/// mp4 içindeki metin altyazıyı (tx3g) okur: her örnek 2 bayt uzunluk + UTF-8 metin.
func readTextTrack(_ asset: AVAsset, _ id: CMPersistentTrackID) -> [Cue] {
    guard let track = asset.tracks(withMediaType: .subtitle).first(where: { $0.trackID == id }), let rd = try? AVAssetReader(asset: asset) else { return [] }
    let out = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
    guard rd.canAdd(out) else { return [] }
    rd.add(out)
    guard rd.startReading() else { return [] }
    var cues: [Cue] = []
    while let b = out.copyNextSampleBuffer() {
        guard let block = CMSampleBufferGetDataBuffer(b) else { continue }
        let total = CMBlockBufferGetDataLength(block)
        var offset = 0
        for i in 0..<CMSampleBufferGetNumSamples(b) {
            let n = CMSampleBufferGetSampleSize(b, at: i)
            var info = CMSampleTimingInfo()
            defer { offset += n }
            guard n > 2, offset + n <= total, CMSampleBufferGetSampleTimingInfo(b, at: i, timingInfoOut: &info) == noErr else { continue }
            var raw = [UInt8](repeating: 0, count: n)
            guard CMBlockBufferCopyDataBytes(block, atOffset: offset, dataLength: n, destination: &raw) == kCMBlockBufferNoErr else { continue }
            let len = Int(raw[0]) << 8 | Int(raw[1])
            guard len > 0, len + 2 <= n else { continue }
            let text = decodeText(Data(raw[2..<(2 + len)])).trimmingCharacters(in: .whitespacesAndNewlines)
            let a = info.presentationTimeStamp.seconds, d = info.duration.seconds
            if !text.isEmpty, a.isFinite, d.isFinite, d > 0 { cues.append(Cue(start: a, end: a + d, text: text)) }
        }
    }
    return cues.sorted { $0.start < $1.start }
}

enum Loop: Int { case off, one, all }

extension PlayerWindow {

    // MARK: Ekran yazısı

    func buildOSD(in root: NSView) {
        osdBox.wantsLayer = true
        osdBox.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.65).cgColor
        osdBox.layer?.cornerRadius = 8
        osdBox.isHidden = true
        osd.textColor = .white
        osd.font = .monospacedDigitSystemFont(ofSize: 16, weight: .medium)
        for v in [osdBox, osd] { v.translatesAutoresizingMaskIntoConstraints = false }
        osdBox.addSubview(osd)
        root.addSubview(osdBox)
        NSLayoutConstraint.activate([
            osd.leadingAnchor.constraint(equalTo: osdBox.leadingAnchor, constant: 12),
            osd.trailingAnchor.constraint(equalTo: osdBox.trailingAnchor, constant: -12),
            osd.topAnchor.constraint(equalTo: osdBox.topAnchor, constant: 6),
            osd.bottomAnchor.constraint(equalTo: osdBox.bottomAnchor, constant: -6),
            osdBox.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            osdBox.topAnchor.constraint(equalTo: root.topAnchor, constant: 44),
            osdBox.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -16),
        ])
    }

    /// Görüntünün sağ üstündeki liste düğmesi; oynatma düğmeleri gibi fare oynayınca çıkar, durunca kaybolur.
    func buildListButton(in root: NSView) {
        let b = listButton
        b.image = NSImage(systemSymbolName: "list.bullet", accessibilityDescription: "Oynatma listesi")?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold))
        b.imagePosition = .imageOnly
        b.isBordered = false
        b.refusesFirstResponder = true      // boşluk tuşu videoda kalsın
        b.wantsLayer = true
        b.layer?.cornerRadius = 17
        b.toolTip = "Oynatma listesi (L)"
        b.target = self
        b.action = #selector(toggleList)
        b.isHidden = true
        b.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(b)
        NSLayoutConstraint.activate([
            b.widthAnchor.constraint(equalToConstant: 34),
            b.heightAnchor.constraint(equalToConstant: 34),
            b.trailingAnchor.constraint(equalTo: playerView.trailingAnchor, constant: -16),
            b.topAnchor.constraint(equalTo: root.topAnchor, constant: 44),
            osdBox.trailingAnchor.constraint(lessThanOrEqualTo: b.leadingAnchor, constant: -8),
        ])
        paintListButton()
    }

    /// Liste açıkken renkler ters döner.
    func paintListButton() {
        let open = !listScroll.isHidden
        listButton.contentTintColor = open ? .black : .white
        listButton.layer?.backgroundColor = (open ? NSColor.white.withAlphaComponent(0.85) : NSColor.black.withAlphaComponent(0.65)).cgColor
    }

    func fadeListButton(_ a: CGFloat) {
        guard listButton.alphaValue != a else { return }
        NSAnimationContext.runAnimationGroup { $0.duration = 0.2; listButton.animator().alphaValue = a }
    }

    func show(_ s: String) {
        osd.stringValue = s
        osdBox.isHidden = false
        osdHide?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.osdBox.isHidden = true }
        osdHide = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3, execute: w)
    }

    func showTime() {
        guard let i = player.currentItem else { return }
        show("\(clock(lastSeek ?? player.currentTime().seconds)) / \(clock(i.duration.seconds))")
    }

    func changeVolume(_ d: Float) {
        player.isMuted = false
        player.volume = min(1, max(0, player.volume + d))
        show("Ses %\(Int((player.volume * 100).rounded()))")
    }

    // MARK: Fare

    /// Olay görüntünün üstünde mi (oynatma düğmelerinin ya da listenin değil)?
    func onVideo(_ e: NSEvent) -> Bool {
        guard e.window === window, window.attachedSheet == nil, player.currentItem != nil, let root = window.contentView else { return false }
        let p = e.locationInWindow
        guard playerView.bounds.contains(playerView.convert(p, from: nil)), p.y < window.contentLayoutRect.maxY || window.styleMask.contains(.fullScreen) else { return false }
        var v = root.hitTest(root.convert(p, from: nil))
        while let x = v, x !== playerView {
            if x is NSControl || x is NSVisualEffectView { return false }
            let n = x.className
            if ["Control", "Scrub", "HUD", "Glass", "Button", "Slider"].contains(where: n.contains) { return false }
            v = x.superview
        }
        return true
    }

    func handleMouse(_ e: NSEvent) -> Bool {
        switch e.type {
        case .mouseMoved:
            if e.window === window { showTitlebar() }
            return false
        case .leftMouseDown:
            dragFromVideo = onVideo(e)
            if dragFromVideo, e.clickCount == 2 { dragFromVideo = false; window.toggleFullScreen(nil); return true }
            return false
        case .leftMouseDragged:
            guard dragFromVideo, !window.styleMask.contains(.fullScreen) else { return false }
            dragFromVideo = false
            window.performDrag(with: e)
            return true
        case .rightMouseDown:
            guard onVideo(e), let root = window.contentView else { return false }
            NSMenu.popUpContextMenu(contextMenu(), with: e, for: root)
            return true
        case .scrollWheel:
            guard onVideo(e) else { return false }
            guard e.momentumPhase.isEmpty else { return true }
            if e.phase == .began { scrollX = 0; scrollAxis = 0 }
            let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 10
            let dx = e.scrollingDeltaX * k, dy = e.scrollingDeltaY * k
            if scrollAxis == 0 || e.phase.isEmpty { scrollAxis = abs(dx) > abs(dy) ? 1 : (dy != 0 ? 2 : 0) }   // hareket boyunca tek eksen
            if scrollAxis == 2, dy != 0 {
                changeVolume(Float((e.isDirectionInvertedFromDevice ? -dy : dy) * 0.003))
            } else if scrollAxis == 1 {
                scrollX += e.isDirectionInvertedFromDevice ? -dx : dx
                let steps = (scrollX / 20).rounded(.towardZero)
                if steps != 0 { scrollX -= steps * 20; seek(by: Double(steps) * 2) }
            }
            return true
        default: return false
        }
    }

    // MARK: Başlık çubuğu: fare durunca kaybolur

    func showTitlebar() {
        setTitlebar(1)
        fadeListButton(1)
        titleHide?.cancel()
        guard player.currentItem != nil else { return }
        if subBottom.constant != -120 { subBottom.constant = -120 }     // altyazı oynatma düğmelerinin üstüne çıkar
        let w = DispatchWorkItem { [weak self] in
            self?.subBottom.constant = -36
            if let self, self.player.currentItem != nil,
               !self.listButton.frame.contains(self.window.mouseLocationOutsideOfEventStream) { self.fadeListButton(0) }
            guard let self, self.player.currentItem != nil, !self.window.styleMask.contains(.fullScreen) else { return }
            if self.window.mouseLocationOutsideOfEventStream.y > self.window.contentLayoutRect.maxY,
               NSMouseInRect(NSEvent.mouseLocation, self.window.frame, false) { return }   // fare düğmelerin üstünde
            self.setTitlebar(0)
        }
        titleHide = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: w)
    }

    func setTitlebar(_ a: CGFloat) {
        guard let bar = window.standardWindowButton(.closeButton)?.superview?.superview, bar.alphaValue != a else { return }
        NSAnimationContext.runAnimationGroup { $0.duration = 0.2; bar.animator().alphaValue = a }
    }

    func windowWillEnterFullScreen(_ n: Notification) { titleHide?.cancel(); setTitlebar(1) }
    func windowDidExitFullScreen(_ n: Notification) { lockAspect(); showTitlebar() }

    // MARK: Pencere oranı

    /// Pencere videonun oranında kalır, siyah bant çıkmaz. Liste açıkken serbesttir.
    func lockAspect() {
        guard !window.styleMask.contains(.fullScreen) else { return }
        if listScroll.isHidden, videoSize.width > 0, videoSize.height > 0 { window.contentAspectRatio = videoSize }
        else { window.resizeIncrements = NSSize(width: 1, height: 1) }
    }

    // MARK: Klasördeki diğer videolar

    func addSiblings(of url: URL) {
        let gen = generation
        // Arka planda: İndirilenler gibi klasörlerde macOS ilk seferde izin sorar
        DispatchQueue.global(qos: .utility).async {
            let files = expand([url.deletingLastPathComponent()])
            DispatchQueue.main.async {
                guard gen == self.generation, self.playlist.count == 1, self.playlist.first == url,
                      let i = files.firstIndex(where: { $0.standardizedFileURL.path == url.standardizedFileURL.path }) else { return }
                self.playlist = files
                self.playlist[i] = url
                self.index = i
                self.reloadList()
            }
        }
    }

    func removeSelected() -> Bool {
        guard window.firstResponder === table, table.selectedRow >= 0, table.selectedRow != index else { return false }
        let r = table.selectedRow
        playlist.remove(at: r)
        if r < index { index -= 1 }
        reloadList()
        return true
    }

    // MARK: Ses, altyazı, bölüm seçimi

    @MainActor func loadTracks(_ asset: AVAsset, _ item: AVPlayerItem, gen: Int) async {
        let a = try? await asset.loadMediaSelectionGroup(for: .audible)
        let l = try? await asset.loadMediaSelectionGroup(for: .legible)
        let langs = (try? await asset.load(.availableChapterLocales))?.map(\.identifier) ?? []
        let ch = langs.isEmpty ? [] : (try? await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: langs)) ?? []
        var named: [(Double, String)] = []
        for (n, g) in ch.enumerated() {
            let t = AVMetadataItem.metadataItems(from: g.items, filteredByIdentifier: .commonIdentifierTitle).first
            let title = (try? await t?.load(.stringValue)) ?? nil
            named.append((g.timeRange.start.seconds, title ?? "Bölüm \(n + 1)"))
        }
        let la = await looseTracks(asset, .audio), ls = await looseTracks(asset, .subtitle)
        guard gen == generation else { return }
        if !la.isEmpty || !ls.isEmpty {
            if !ls.isEmpty, let l { item.select(nil, in: l) }
            for _ in 0..<100 where item.status == .unknown { try? await Task.sleep(nanoseconds: 50_000_000) }   // parçalar ancak hazır olunca kapatılabiliyor
            guard gen == generation else { return }
            looseAudio = la
            looseSubs = ls
            looseAudioID = (la.first { $0.on } ?? la.first)?.id
            let sub = cues.isEmpty ? (ls.first { $0.tag.hasPrefix("tr") || $0.tag == "tur" } ?? ls.first { $0.on })?.id : nil
            applyLoose()
            loadLooseSub(sub)
        }
        audible = la.isEmpty ? a : nil
        legible = ls.isEmpty ? l : nil
        chapters = named
        // Dışarıdan altyazı yoksa dosyanın içindeki Türkçe altyazı kendiliğinden açılır
        if cues.isEmpty, let l = legible, let tr = l.options.first(where: { $0.extendedLanguageTag?.hasPrefix("tr") == true }) { item.select(tr, in: l) }
        else if !cues.isEmpty, let l = legible { item.select(nil, in: l) }
        applySubSize()
    }

    /// Aynı türden parçalar birden çok gruba dağılmışsa listeler; düzgün dosyada boştur.
    @MainActor func looseTracks(_ asset: AVAsset, _ type: AVMediaType) async -> [LooseTrack] {
        guard let tracks = try? await asset.loadTracks(withMediaType: type), tracks.count > 1,
              let groups = try? await asset.load(.trackGroups) else { return [] }
        let ids = Set(tracks.map(\.trackID))
        guard !groups.contains(where: { ids.isSubset(of: Set($0.trackIDs.map(\.int32Value))) }) else { return [] }
        var out: [LooseTrack] = []
        for (n, t) in tracks.enumerated() {
            let ext = (try? await t.load(.extendedLanguageTag)) ?? nil, code = (try? await t.load(.languageCode)) ?? nil
            let tag = ext ?? code ?? ""
            let lang = tag.isEmpty || tag == "und" ? nil : Locale(identifier: "tr").localizedString(forLanguageCode: tag)
            var name = lang ?? "Parça \(n + 1)"
            if out.contains(where: { $0.name == name }) { name += " (\(n + 1))" }
            let on = (try? await t.load(.isEnabled)) ?? false
            out.append(LooseTrack(id: t.trackID, name: name, tag: tag, on: on))
        }
        return out
    }

    /// Apple bu dosyalarda altyazıyı ekrana çizmiyor: metni dosyadan okuyup kendimiz gösteririz (gecikme ayarı da çalışır).
    func loadLooseSub(_ id: CMPersistentTrackID?) {
        looseSubID = id
        guard let id, let asset = player.currentItem?.asset, let t = looseSubs.first(where: { $0.id == id }) else { return }
        let gen = generation
        DispatchQueue.global(qos: .userInitiated).async {
            let new = readTextTrack(asset, id)
            DispatchQueue.main.async {
                guard gen == self.generation, self.looseSubID == id else { return }
                self.setCues(new, name: t.name)
            }
        }
    }

    func applyLoose() {
        for t in player.currentItem?.tracks ?? [] {
            guard let a = t.assetTrack else { continue }
            let want: Bool
            if a.mediaType == .audio, !looseAudio.isEmpty { want = a.trackID == looseAudioID }
            else if a.mediaType == .subtitle, !looseSubs.isEmpty { want = false }
            else { continue }
            if t.isEnabled != want { t.isEnabled = want }
        }
    }

    @objc func pickLooseAudio(_ m: NSMenuItem) { looseAudioID = CMPersistentTrackID(m.tag); applyLoose(); show("Ses: \(m.title)") }
    @objc func pickLooseSub(_ m: NSMenuItem) { clearSubtitles(); loadLooseSub(CMPersistentTrackID(m.tag)); show("Altyazı: \(m.title)") }

    func selected(_ g: AVMediaSelectionGroup?) -> AVMediaSelectionOption? {
        guard let g else { return nil }
        return player.currentItem?.currentMediaSelection.selectedMediaOption(in: g)
    }

    @objc func pickAudio(_ m: NSMenuItem) {
        guard let o = m.representedObject as? AVMediaSelectionOption, let g = audible else { return }
        player.currentItem?.select(o, in: g)
        show("Ses: \(m.title)")
    }

    @objc func pickSubtitle(_ m: NSMenuItem) {
        guard let o = m.representedObject as? AVMediaSelectionOption, let g = legible else { return }
        clearSubtitles()
        player.currentItem?.select(o, in: g)
        show("Altyazı: \(m.title)")
    }

    @objc func subtitlesOff() {
        clearSubtitles()
        if let g = legible { player.currentItem?.select(nil, in: g) }
        looseSubID = nil
        applyLoose()
        show("Altyazı kapalı")
    }

    @objc func pickChapter(_ m: NSMenuItem) {
        guard chapters.indices.contains(m.tag) else { return }
        seek(to: chapters[m.tag].0)
        show(chapters[m.tag].1)
    }

    @objc func cycleAudio() {
        if let i = looseAudio.firstIndex(where: { $0.id == looseAudioID }) {
            let n = (i + 1) % looseAudio.count
            looseAudioID = looseAudio[n].id
            applyLoose()
            show("Ses: \(looseAudio[n].name) (\(n + 1)/\(looseAudio.count))")
            return
        }
        guard let g = audible, g.options.count > 1 else { show("Tek ses parçası var"); return }
        let i = selected(g).flatMap { g.options.firstIndex(of: $0) } ?? -1
        let n = (i + 1) % g.options.count
        player.currentItem?.select(g.options[n], in: g)
        show("Ses: \(g.options[n].displayName) (\(n + 1)/\(g.options.count))")
    }

    // MARK: Altyazı ayarları

    @objc func subLater() { shiftSubs(0.1) }
    @objc func subEarlier() { shiftSubs(-0.1) }
    func shiftSubs(_ d: Double) {
        guard !cues.isEmpty else { show("Gecikme yalnızca srt/vtt dosyasında ayarlanır"); return }
        subDelay = ((subDelay + d) * 10).rounded() / 10
        show(String(format: "Altyazı gecikmesi %+.1f sn", subDelay))
        refreshSubtitle(player.currentTime().seconds)
    }

    @objc func subBigger() { resizeSubs(0.1) }
    @objc func subSmaller() { resizeSubs(-0.1) }
    func resizeSubs(_ d: Double) {
        subScale = min(2.5, max(0.5, ((subScale + d) * 10).rounded() / 10))
        UserDefaults.standard.set(subScale, forKey: "subScale")
        applySubSize()
        show("Altyazı boyutu %\(Int((subScale * 100).rounded()))")
    }

    /// Boyut pencereyle birlikte büyür; tam ekranda da okunur.
    func applySubSize() {
        let h = playerView.bounds.height
        subLabel.font = .systemFont(ofSize: max(12, (h > 0 ? h : 540) * 0.045 * subScale), weight: .medium)
        guard let item = player.currentItem else { return }
        let attrs = [kCMTextMarkupAttribute_RelativeFontSize as String: subScale * 100]
        item.textStyleRules = subScale == 1 ? nil : AVTextStyleRule(textMarkupAttributes: attrs).map { [$0] }
    }

    func windowDidResize(_ n: Notification) { if !cues.isEmpty { applySubSize() } }

    // MARK: Tekrar

    @objc func setLoop(_ m: NSMenuItem) {
        loop = loop.rawValue == m.tag ? .off : Loop(rawValue: m.tag) ?? .off
        show(["Tekrar kapalı", "Bu video tekrar ediyor", "Liste tekrar ediyor"][loop.rawValue])
    }

    /// İlk basış A, ikinci basış B, üçüncü basış kapatır.
    @objc func abLoop() {
        guard player.currentItem != nil else { return }
        let t = player.currentTime().seconds
        if abStart == nil { abStart = t; show("A: \(clock(t))"); return }
        if abObserver == nil, let a = abStart, t > a + 0.3 {
            abObserver = player.addBoundaryTimeObserver(forTimes: [NSValue(time: CMTime(seconds: t, preferredTimescale: 600))], queue: .main) { [weak self] in
                self?.player.seek(to: CMTime(seconds: a, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            }
            show("A-B tekrarı: \(clock(a)) – \(clock(t))")
            player.seek(to: CMTime(seconds: a, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            return
        }
        clearAB()
        show("A-B tekrarı kapalı")
    }

    func clearAB() {
        if let o = abObserver { player.removeTimeObserver(o) }
        abObserver = nil
        abStart = nil
    }

    // MARK: Kare, zamana git, ekran görüntüsü

    func step(_ n: Int) {
        guard let item = player.currentItem else { return }
        player.pause()
        // step(byCount:) bazı dosyalarda çeyrek saniye atlıyor; kare süresi kadar kesin atlama yap
        let fps = Double(item.tracks.first { $0.assetTrack?.mediaType == .video }?.assetTrack?.nominalFrameRate ?? 0)
        let t = max(0, (lastSeek ?? player.currentTime().seconds) + Double(n) / (fps > 0 ? fps : 25))
        lastSeek = t
        player.seek(to: CMTime(seconds: t, preferredTimescale: 90000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] ok in
            if ok { DispatchQueue.main.async { if self?.lastSeek == t { self?.lastSeek = nil } } }
        }
        show(n > 0 ? "Sonraki kare" : "Önceki kare")
    }
    @objc func stepForward() { step(1) }
    @objc func stepBack() { step(-1) }

    @objc func goToTime() {
        guard player.currentItem != nil else { return }
        let a = NSAlert(), f = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        a.messageText = "Zamana git"
        a.informativeText = "Örnek: 1:30 ya da 1:02:03"
        f.stringValue = clock(player.currentTime().seconds)
        a.accessoryView = f
        a.addButton(withTitle: "Git")
        a.addButton(withTitle: "Vazgeç")
        a.window.initialFirstResponder = f
        a.beginSheetModal(for: window) { r in
            if r == .alertFirstButtonReturn, let t = parseClock(f.stringValue) { self.seek(to: t); self.showTime() }
        }
    }

    @objc func screenshot() {
        guard let item = player.currentItem, let url = current else { return }
        let g = AVAssetImageGenerator(asset: item.asset), at = player.currentTime()
        g.appliesPreferredTrackTransform = true
        g.videoComposition = item.videoComposition
        g.requestedTimeToleranceBefore = .zero
        g.requestedTimeToleranceAfter = .zero
        g.generateCGImageAsynchronously(for: at) { img, _, _ in
            let dir = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0].appendingPathComponent("Sade")
            let name = url.deletingPathExtension().lastPathComponent + " " + clock(at.seconds).replacingOccurrences(of: ":", with: ".")
            var out = dir.appendingPathComponent(name + ".png"), n = 2
            while FileManager.default.fileExists(atPath: out.path) { out = dir.appendingPathComponent("\(name) (\(n)).png"); n += 1 }
            var ok = false
            if let img, let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) {
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                ok = (try? png.write(to: out)) != nil
            }
            DispatchQueue.main.async { self.show(ok ? "Kaydedildi: Resimler/Sade" : "Ekran görüntüsü alınamadı") }
        }
    }

    // MARK: Döndürme ve doldurma

    @objc func rotate() { turns = (turns + 1) % 4; applyTransform() }
    @objc func mirror() { flipped.toggle(); applyTransform() }
    @objc func toggleFill() {
        playerView.videoGravity = playerView.videoGravity == .resizeAspect ? .resizeAspectFill : .resizeAspect
        show(playerView.videoGravity == .resizeAspect ? "Sığdır" : "Doldur (kenarlar kırpılır)")
    }

    /// Yalnızca döndürme/aynalama açıkken görüntü ek işlemden geçer; normalde hiç maliyeti yok.
    func applyTransform() {
        guard let item = player.currentItem else { return }
        let gen = generation, turns = turns, flipped = flipped
        show(turns == 0 && !flipped ? "Normal yön" : "\(turns * 90)°" + (flipped ? " · ayna" : ""))
        Task { @MainActor in
            guard let track = try? await item.asset.loadTracks(withMediaType: .video).first,
                  let (natural, pref, fps, dur) = try? await (track.load(.naturalSize), track.load(.preferredTransform), track.load(.nominalFrameRate), item.asset.load(.duration)),
                  gen == self.generation, turns == self.turns, flipped == self.flipped else { return }
            var t = pref.concatenating(CGAffineTransform(rotationAngle: CGFloat(turns) * .pi / 2))
            if flipped { t = t.concatenating(CGAffineTransform(scaleX: -1, y: 1)) }
            let box = CGRect(origin: .zero, size: natural).applying(t)
            t = t.concatenating(CGAffineTransform(translationX: -box.minX, y: -box.minY))
            let size = NSSize(width: box.width.rounded(), height: box.height.rounded())
            if turns == 0, !flipped {
                item.videoComposition = nil
            } else {
                let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
                layer.setTransform(t, at: .zero)
                let ins = AVMutableVideoCompositionInstruction()
                ins.timeRange = CMTimeRange(start: .zero, duration: dur)
                ins.layerInstructions = [layer]
                let c = AVMutableVideoComposition()
                c.renderSize = size
                c.frameDuration = CMTime(value: 1000, timescale: CMTimeScale((fps > 0 ? fps : 30) * 1000))
                c.instructions = [ins]
                item.videoComposition = c
            }
            self.videoSize = size
            self.sized = false
            self.fitWindow(size)
        }
    }

    // MARK: Menüler

    func contextMenu() -> NSMenu {
        let m = NSMenu()
        [item(player.timeControlStatus == .paused ? "Oynat" : "Duraklat", #selector(togglePlay)), .separator(),
         sub("Ses parçası", by: self), sub("Altyazı", by: self), sub("Bölümler", by: self), speedMenu(), loopMenu(), .separator(),
         item("Ekran görüntüsü", #selector(screenshot)), item("90° döndür", #selector(rotate)), item("Aynala", #selector(mirror)),
         item("Ekranı doldur", #selector(toggleFill)), .separator(),
         item("Oynatma listesi", #selector(toggleList)), item("Her zaman üstte", #selector(toggleFloat)),
         item("Tam ekran", #selector(NSWindow.toggleFullScreen(_:)))].forEach(m.addItem)
        target(m)
        return m
    }

    /// Sağ tıklanan pencere önde olmayabilir: öğeleri doğrudan bu pencereye bağla.
    func target(_ m: NSMenu) {
        for i in m.items {
            if let s = i.submenu { target(s) } else if let a = i.action { i.target = responds(to: a) ? self : window }
        }
    }

    func menuNeedsUpdate(_ m: NSMenu) { fill(m) }

    func fill(_ m: NSMenu) {
        m.removeAllItems()
        func options(_ g: AVMediaSelectionGroup?, _ a: Selector) {
            let on = selected(g)
            // Apple her altyazıya bir de "yalnızca zorunlu" eşi ekliyor; menüde gereksiz
            let opts = (g?.options ?? []).filter { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }
            for (n, o) in opts.enumerated() {
                let same = opts.filter { $0.displayName == o.displayName }.count > 1
                let i = item(o.displayName + (same ? " (\(n + 1))" : ""), a)
                i.representedObject = o
                i.state = o == on ? .on : .off
                m.addItem(i)
            }
        }
        func loose(_ ts: [LooseTrack], _ id: CMPersistentTrackID?, _ a: Selector) {
            for t in ts { let i = item(t.name, a, tag: Int(t.id)); i.state = t.id == id ? .on : .off; m.addItem(i) }
        }
        switch m.title {
        case "Ses parçası":
            options(audible, #selector(pickAudio(_:)))
            loose(looseAudio, looseAudioID, #selector(pickLooseAudio(_:)))
        case "Altyazı":
            let off = item("Kapalı", #selector(subtitlesOff))
            off.state = cues.isEmpty && selected(legible) == nil && looseSubID == nil ? .on : .off
            m.addItem(off)
            if !cues.isEmpty, looseSubID == nil { let i = item(subName, nil); i.state = .on; m.addItem(i) }
            options(legible, #selector(pickSubtitle(_:)))
            loose(looseSubs, looseSubID, #selector(pickLooseSub(_:)))
            [.separator(), item("Dosyadan yükle…", #selector(subtitlePanel)), .separator(),
             item("Daha büyük", #selector(subBigger)), item("Daha küçük", #selector(subSmaller)),
             item("Daha geç göster (H)", #selector(subLater)), item("Daha erken göster (G)", #selector(subEarlier))].forEach(m.addItem)
        case "Bölümler":
            for (n, c) in chapters.enumerated() { m.addItem(item("\(clock(c.0))  \(c.1)", #selector(pickChapter(_:)), tag: n)) }
        default: break
        }
        if m.items.isEmpty { m.addItem(item("Yok", nil)) }
        target(m)
    }

    @objc func togglePlay() { player.timeControlStatus == .paused ? player.play() : player.pause() }
}

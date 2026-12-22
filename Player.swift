// Oynatıcı penceresi: her pencerenin kendi AVPlayer'ı, listesi ve altyazısı var.
// Video değişince eskisi bellekten atılır; pencere kapanınca hepsi gider.
// mkv, avi, ts, webm gibi dosyaları Converter.swift geçici mp4'e çevirir (ffmpeg gerekir).

import Cocoa
import AVKit
import AVFoundation
import UniformTypeIdentifiers

let nativeExts: Set<String> = ["mp4", "m4v", "mov", "mp3", "m4a", "aac", "wav", "aiff"]
let otherExts: Set<String> = ["mkv", "avi", "ts", "webm", "flv", "wmv", "mts", "m2ts", "mpg", "mpeg", "ogv", "vob", "3gp", "asf", "divx", "m2v", "f4v", "rmvb", "ogg", "opus", "flac", "wma"]
let mediaExts = nativeExts.union(otherExts)
let subtitleExts: Set<String> = ["srt", "vtt"]

/// Klasörleri içindeki videolara açar.
func expand(_ urls: [URL]) -> [URL] {
    urls.flatMap { u -> [URL] in
        guard (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return [u] }
        let files = (try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return files.filter { mediaExts.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}

// MARK: - Altyazı

struct Cue { let start: Double; let end: Double; let text: String }

func decodeText(_ data: Data) -> String {
    if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]),
       let s = String(data: data, encoding: .utf16) { return s }
    // Türkçe altyazılar çoğu zaman Windows-1254 kodludur
    return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1254) ?? ""
}

func parseTime(_ s: String) -> Double? {
    let first = s.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
    let parts = first.replacingOccurrences(of: ",", with: ".").split(separator: ":").map { Double($0) }
    guard parts.count >= 2, !parts.contains(where: { $0 == nil }) else { return nil }
    return parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 }
}

func parseSubtitles(_ raw: String) -> [Cue] {
    let text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    var cues: [Cue] = []
    for block in text.components(separatedBy: "\n\n") {
        let lines = block.components(separatedBy: "\n")
        guard let i = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
        let t = lines[i].components(separatedBy: "-->")
        guard t.count == 2, let a = parseTime(t[0]), let b = parseTime(t[1]), b > a else { continue }
        let body = lines[(i + 1)...].joined(separator: "\n")
            .replacingOccurrences(of: "<[^>]+>|\\{\\\\[^}]*\\}", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !body.isEmpty { cues.append(Cue(start: a, end: b, text: body)) }
    }
    return cues.sorted { $0.start < $1.start }
}

func cueText(_ cues: [Cue], at t: Double) -> String {
    var lo = 0, hi = cues.count            // başlangıcı t'den sonra olan ilk altyazı
    while lo < hi { let m = (lo + hi) / 2; if cues[m].start <= t { lo = m + 1 } else { hi = m } }
    return cues[max(0, lo - 3)..<lo].filter { $0.end > t }.map(\.text).joined(separator: "\n")
}

// MARK: - Kaldığı yer

enum Resume {
    static let key = "positions"
    static func get(_ url: URL) -> Double? {
        (UserDefaults.standard.dictionary(forKey: key)?[url.path] as? [Double])?.first
    }
    static func set(_ url: URL, _ seconds: Double?) {
        var d = (UserDefaults.standard.dictionary(forKey: key) as? [String: [Double]]) ?? [:]
        d[url.path] = seconds.map { [$0, Date().timeIntervalSince1970] }
        if d.count > 300, let oldest = d.min(by: { ($0.value.last ?? 0) < ($1.value.last ?? 0) }) { d[oldest.key] = nil }
        UserDefaults.standard.set(d, forKey: key)
    }
}

// MARK: - Sürükle bırak

final class DropView: NSView {
    var onDrop: (([URL]) -> Void)?
    override init(frame: NSRect) { super.init(frame: frame); registerForDraggedTypes([.fileURL]) }
    required init?(coder: NSCoder) { fatalError() }
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        let urls = s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        onDrop?(urls)
        return !urls.isEmpty
    }
}

/// Simge düğmeleri kendi boyuna pay ekliyor, daire ezik çıkıyor: payı kaldır.
final class RoundButton: NSButton {
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
}

// MARK: - Pencere

final class PlayerWindow: NSObject, NSWindowDelegate, NSMenuItemValidation, NSMenuDelegate,
                          AVPlayerViewPictureInPictureDelegate, NSTableViewDataSource, NSTableViewDelegate {
    var window: NSWindow!
    let player = AVPlayer()
    let playerView = AVPlayerView()
    let table = NSTableView()
    let listScroll = NSScrollView()
    let hint = NSTextField(labelWithString: "Video aç (⌘O) ya da buraya sürükle")
    let subLabel = NSTextField(wrappingLabelWithString: "")
    let subBox = NSView()

    var playlist: [URL] = []
    var index = -1
    var generation = 0              // geç gelen yüklemeleri ayıklamak için
    var cues: [Cue] = []
    var subObserver: Any?
    var statusObs: NSKeyValueObservation?
    var rateObs: NSKeyValueObservation?
    var frameObs: NSKeyValueObservation?
    var pipActive = false
    var videoOff = false
    var forceHidden: Bool?          // yalnızca test: pencere görünmüyormuş gibi
    var sized = false
    var converter: Converter?
    var pendingSub: URL?            // videoyla birlikte açılan altyazı

    // Extras.swift'in durumu
    let osd = NSTextField(labelWithString: "")
    let osdBox = NSView()
    let listButton = RoundButton()
    var osdHide: DispatchWorkItem?
    var titleHide: DispatchWorkItem?
    var dragFromVideo = false
    var subBottom: NSLayoutConstraint!
    var looseAudio: [LooseTrack] = [], looseSubs: [LooseTrack] = []   // bkz. LooseTrack
    var looseAudioID: CMPersistentTrackID?, looseSubID: CMPersistentTrackID?
    var awake: NSObjectProtocol?    // ekranı açık tutan kayıt
    var scrollX: CGFloat = 0
    var scrollAxis = 0
    var lastSeek: Double?           // süren atlamanın hedefi; art arda basışlar birikir
    var videoSize = NSSize.zero
    var audible: AVMediaSelectionGroup?
    var legible: AVMediaSelectionGroup?
    var chapters: [(Double, String)] = []
    var subName = ""
    var subDelay = 0.0
    var subScale = UserDefaults.standard.object(forKey: "subScale") as? Double ?? 1
    var loop = Loop.off
    var abStart: Double?
    var abObserver: Any?
    var turns = 0
    var flipped = false

    var current: URL? { playlist.indices.contains(index) ? playlist[index] : nil }

    // MARK: Kurulum

    override init() {
        super.init()
        buildWindow()
        player.allowsExternalPlayback = false
        player.actionAtItemEnd = .pause
        player.appliesMediaSelectionCriteriaAutomatically = false   // yoksa bizim altyazı seçimimizi eziyor
        rateObs = player.observe(\.timeControlStatus) { [weak self] p, _ in
            DispatchQueue.main.async {
                if p.timeControlStatus == .paused { self?.savePosition() }
                self?.updateAwake()
            }
        }
        frameObs = playerView.observe(\.isReadyForDisplay) { [weak self] _, _ in DispatchQueue.main.async { self?.updateVideoTracks() } }
        NotificationCenter.default.addObserver(self, selector: #selector(ended(_:)), name: AVPlayerItem.didPlayToEndTimeNotification, object: nil)
        player.volume = UserDefaults.standard.object(forKey: "volume") as? Float ?? 1
    }

    func bringForward() {
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    func saveVolume() { UserDefaults.standard.set(player.volume, forKey: "volume") }

    func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 540),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Sade"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 320, height: 180)
        window.backgroundColor = .black
        window.appearance = NSAppearance(named: .darkAqua)
        window.acceptsMouseMovedEvents = true
        window.collectionBehavior = [.fullScreenPrimary]
        window.tabbingMode = .disallowed
        window.delegate = self
        window.center()

        let root = DropView(frame: .zero)
        root.onDrop = { [weak self] urls in self?.dropped(urls) }
        window.contentView = root

        playerView.player = player
        playerView.controlsStyle = .floating
        playerView.allowsPictureInPicturePlayback = true
        playerView.pictureInPictureDelegate = self
        playerView.showsFullScreenToggleButton = false   // tam ekranı pencere yönetir (F / yeşil düğme)
        playerView.updatesNowPlayingInfoCenter = true

        let col = NSTableColumn(identifier: .init("f"))
        table.addTableColumn(col)
        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(playClicked)
        listScroll.documentView = table
        listScroll.hasVerticalScroller = true
        listScroll.isHidden = true

        let stack = NSStackView(views: [playerView, listScroll])
        stack.spacing = 0
        stack.orientation = .horizontal
        stack.distribution = .fill
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        hint.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize: 17)
        hint.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(hint)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            playerView.heightAnchor.constraint(equalTo: stack.heightAnchor),
            listScroll.heightAnchor.constraint(equalTo: stack.heightAnchor),
            listScroll.widthAnchor.constraint(equalToConstant: 240),
            hint.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            hint.centerYAnchor.constraint(equalTo: root.centerYAnchor),
        ])
        buildSubtitleOverlay()
        buildOSD(in: root)
        buildListButton(in: root)
    }

    func buildSubtitleOverlay() {
        guard let o = playerView.contentOverlayView else { return }
        subBox.wantsLayer = true
        subBox.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
        subBox.layer?.cornerRadius = 6
        subBox.isHidden = true
        subBox.translatesAutoresizingMaskIntoConstraints = false
        subLabel.textColor = .white
        subLabel.font = .systemFont(ofSize: 24, weight: .medium)
        subLabel.alignment = .center
        subLabel.isSelectable = false
        subLabel.translatesAutoresizingMaskIntoConstraints = false
        subBox.addSubview(subLabel)
        o.addSubview(subBox)
        subBottom = subBox.bottomAnchor.constraint(equalTo: o.bottomAnchor, constant: -36)
        NSLayoutConstraint.activate([
            subLabel.leadingAnchor.constraint(equalTo: subBox.leadingAnchor, constant: 10),
            subLabel.trailingAnchor.constraint(equalTo: subBox.trailingAnchor, constant: -10),
            subLabel.topAnchor.constraint(equalTo: subBox.topAnchor, constant: 4),
            subLabel.bottomAnchor.constraint(equalTo: subBox.bottomAnchor, constant: -4),
            subBox.centerXAnchor.constraint(equalTo: o.centerXAnchor),
            subBottom,
            subBox.widthAnchor.constraint(lessThanOrEqualTo: o.widthAnchor, multiplier: 0.85),
        ])
    }

    // MARK: Dosya açma

    /// Bırakılan video listeye eklenir; "ayrı pencerelerde aç" seçiliyse kendi penceresini alır. Altyazı bu pencereye yüklenir.
    func dropped(_ urls: [URL]) {
        let onlySubs = urls.allSatisfy { subtitleExts.contains($0.pathExtension.lowercased()) }
        if sade.separate, !onlySubs { sade.open(urls) } else { open(urls, append: true) }
    }

    func open(_ urls: [URL], append: Bool, siblings: Bool = true) {
        let all = expand(urls)
        let sub = all.first { subtitleExts.contains($0.pathExtension.lowercased()) }
        let media = all.filter { mediaExts.contains($0.pathExtension.lowercased()) }
        guard !media.isEmpty else { if let sub { loadSubtitles(sub) }; return }
        savePosition()
        let start = append ? playlist.count : 0
        playlist = append ? playlist + media : media
        index = -1
        setList(hidden: playlist.count < 2)
        play(start)
        pendingSub = sub            // video hazır olunca yüklenir
        if siblings, !append, urls.count == 1, media == urls { addSiblings(of: media[0]) }
    }

    // MARK: Oynatma

    func play(_ i: Int) {
        guard playlist.indices.contains(i) else { return }
        savePosition()
        unload()
        index = i
        let url = playlist[i]
        hint.isHidden = true
        window.title = url.lastPathComponent
        window.representedURL = url
        reloadList()
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        showTitlebar()

        if nativeExts.contains(url.pathExtension.lowercased()) {
            load(url, from: url, retry: { self.convert(url, forceEncode: false) })
        } else {
            convert(url, forceEncode: false)
        }
    }

    /// `file` oynatılan dosya (dönüştürülmüşse geçici kopya), `url` kullanıcının dosyası.
    func load(_ url: URL, from file: URL, retry: @escaping () -> Void) {
        let gen = generation
        let asset = AVURLAsset(url: file)
        Task { @MainActor in
            let ok = (try? await asset.load(.isPlayable)) ?? false
            guard gen == self.generation else { return }
            guard ok else { retry(); return }
            let item = AVPlayerItem(asset: asset)
            var retried = false
            self.statusObs = item.observe(\.status) { it, _ in
                DispatchQueue.main.async {
                    guard gen == self.generation else { return }
                    if it.status == .failed, !retried { retried = true; self.player.replaceCurrentItem(with: nil); retry() }
                    if it.status == .readyToPlay { self.videoSize = it.presentationSize; self.fitWindow(it.presentationSize); self.updateVideoTracks(); self.applyLoose(); self.updateAwake(); self.showTitlebar() }
                }
            }
            self.player.replaceCurrentItem(with: item)
            if let t = Resume.get(url) { await self.player.seek(to: CMTime(seconds: t, preferredTimescale: 600)) }
            guard gen == self.generation else { return }
            if let s = self.pendingSub { self.pendingSub = nil; self.loadSubtitles(s) }
            else { for ext in subtitleExts.sorted() {
                let s = url.deletingPathExtension().appendingPathExtension(ext)
                if FileManager.default.fileExists(atPath: s.path) { self.loadSubtitles(s); break }
            } }
            await self.loadTracks(asset, item, gen: gen)
            guard gen == self.generation else { return }
            self.player.play()
        }
    }

    func convert(_ url: URL, forceEncode: Bool) {
        guard Converter.available else { failed(url, "Bu tür için ffmpeg gerekiyor: brew install ffmpeg"); return }
        converter?.discard()
        let c = Converter(), gen = generation
        converter = c
        updateAwake()
        hint.stringValue = "Hazırlanıyor…"
        hint.isHidden = false
        c.start(url, forceEncode: forceEncode, progress: { f, copied in
            guard gen == self.generation, self.converter === c else { return }
            self.hint.stringValue = (copied ? "Hazırlanıyor" : "Eski biçim dönüştürülüyor") + " · %\(Int(f * 100))"
        }, done: { r in
            guard gen == self.generation, self.converter === c else { c.discard(); return }
            self.hint.isHidden = true
            switch r {
            case .done(let file, let copied):
                // Kopyalanan görüntü açılmazsa bir kez de yeniden kodlayarak dene
                self.load(url, from: file, retry: { copied && !forceEncode ? self.convert(url, forceEncode: true) : self.failed(url, "Görüntü çözülemedi") })
            case .failed(let why): self.failed(url, why)
            case .cancelled: break
            }
        })
    }

    func unload() {
        generation += 1
        pendingSub = nil
        statusObs = nil
        clearSubtitles()
        clearAB()
        looseAudio = []; looseSubs = []; looseAudioID = nil; looseSubID = nil
        audible = nil
        legible = nil
        chapters = []
        lastSeek = nil
        turns = 0
        flipped = false
        videoSize = .zero
        videoOff = false
        player.replaceCurrentItem(with: nil)
        converter?.discard()
        converter = nil
        updateAwake()
        hint.isHidden = true
    }

    func failed(_ url: URL, _ why: String) {
        unload()
        let a = NSAlert()
        a.messageText = "Bu video burada açılamadı"
        a.informativeText = url.lastPathComponent + "\n" + why
        let iina = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.colliderli.iina")
        if iina != nil { a.addButton(withTitle: "IINA ile aç") }
        a.addButton(withTitle: iina != nil ? "Vazgeç" : "Tamam")
        if a.runModal() == .alertFirstButtonReturn, let iina {
            NSWorkspace.shared.open([url], withApplicationAt: iina, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    /// İlk videoda ekrana göre boyutlanır; sonrakilerde genişlik korunur, yükseklik videoya uyar.
    func fitWindow(_ size: NSSize) {
        guard size.width > 0, size.height > 0, !window.styleMask.contains(.fullScreen),
              let vis = window.screen?.visibleFrame else { return }
        let side: CGFloat = listScroll.isHidden ? 0 : listWidth
        var w = sized ? window.frame.width - side : size.width
        w = max(320, min(w, vis.width * (sized ? 1 : 0.75) - side, vis.height * (sized ? 1 : 0.75) * size.width / size.height))
        let new = NSSize(width: w + side, height: max(180, w * size.height / size.width))
        let c = NSPoint(x: window.frame.midX, y: window.frame.midY)
        window.resizeIncrements = NSSize(width: 1, height: 1)
        var f = NSRect(x: c.x - new.width / 2, y: c.y - new.height / 2, width: new.width, height: new.height)
        f.origin.x = max(vis.minX, min(f.origin.x, vis.maxX - f.width))
        f.origin.y = max(vis.minY, min(f.origin.y, vis.maxY - f.height))
        if !sized {                 // başka bir pencerenin tam üstüne açılma
            let others = sade.players.filter { $0 !== self && $0.window.isVisible }.map(\.window.frame)
            while others.contains(where: { abs($0.minX - f.minX) < 15 && abs($0.maxY - f.maxY) < 15 }) { f.origin.x += 30; f.origin.y -= 30 }
        }
        window.setFrame(f, display: true)
        sized = true
        lockAspect()
    }

    func savePosition() {
        guard let url = current, let item = player.currentItem, item.status == .readyToPlay else { return }
        let t = player.currentTime().seconds, d = item.duration.seconds
        guard t.isFinite, d.isFinite, d > 0 else { return }
        Resume.set(url, t < 10 || t > d * 0.97 ? nil : t)
    }

    @objc func ended(_ n: Notification) {
        guard (n.object as? AVPlayerItem) === player.currentItem else { return }
        if loop == .one { player.seek(to: .zero); player.play(); return }
        if index + 1 < playlist.count { play(index + 1) } else if loop == .all { play(0) }
    }

    func seek(by s: Double) {
        guard player.currentItem != nil else { return }
        seek(to: (lastSeek ?? player.currentTime().seconds) + s)
        showTime()
    }

    func seek(to t: Double) {
        guard let item = player.currentItem else { return }
        let d = item.duration.seconds, target = max(0, d.isFinite ? min(t, d) : t)
        lastSeek = target
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: CMTime(seconds: 0.5, preferredTimescale: 600)) { [weak self] ok in
            if ok { DispatchQueue.main.async { if self?.lastSeek == target { self?.lastSeek = nil } } }
        }
    }

    func setSpeed(_ r: Float) {
        let v = min(4, max(0.25, r))
        player.defaultRate = v
        if player.timeControlStatus != .paused { player.rate = v }
        show(String(format: "Hız %.2g×", v))
    }

    // MARK: Enerji: pencere görünmüyorsa görüntüyü çözme, yalnızca ses çalsın

    func windowDidChangeOcclusionState(_ n: Notification) { updateVideoTracks() }

    /// Video oynarken (ya da hazırlanırken) ekran kararmaz. Duraklatınca, pencere görünmeyince ya da yalnızca ses çalarken Mac normal uyur.
    func updateAwake() {
        let seen = window.occlusionState.contains(.visible) || pipActive
        let playing = player.timeControlStatus != .paused && player.currentItem != nil && videoSize.width > 0
        let preparing = converter != nil && player.currentItem == nil
        let want = seen && (playing || preparing)
        if want, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled], reason: "Video oynuyor")
        } else if !want, let a = awake {
            ProcessInfo.processInfo.endActivity(a)
            awake = nil
        }
    }

    func updateVideoTracks() {
        updateAwake()
        let hide = forceHidden ?? (!window.occlusionState.contains(.visible) && !pipActive)
        guard hide != videoOff, let item = player.currentItem, item.status == .readyToPlay else { return }
        // İlk kare çizilmeden kapatılırsa Apple videoyu 16:9 sayıyor: kareyi bekle. Yine de olursa aşağıda onarılıyor.
        if hide, !playerView.isReadyForDisplay, !CommandLine.arguments.contains("--early") { return }
        videoOff = hide
        for t in item.tracks where t.assetTrack?.mediaType == .video { t.isEnabled = !hide }
        let p = item.presentationSize
        if !hide, videoSize.height > 0, p.height > 0, abs(p.width / p.height - videoSize.width / videoSize.height) > 0.01 {
            // Oran bozulmuş, görüntü ezik çıkacak: aynı öğeyi söküp takmak düzeltiyor
            let playing = player.timeControlStatus != .paused, at = player.currentTime()
            player.replaceCurrentItem(with: nil)
            player.replaceCurrentItem(with: item)
            player.seek(to: at, toleranceBefore: .zero, toleranceAfter: .zero)
            applyLoose()
            if playing { player.play() }
        }
    }

    func playerViewWillStartPicture(inPicture v: AVPlayerView) { pipActive = true; updateVideoTracks() }
    func playerViewDidStopPicture(inPicture v: AVPlayerView) { pipActive = false; updateVideoTracks() }
    func playerViewShouldAutomaticallyDismissAtPicture(inPictureStart v: AVPlayerView) -> Bool { false }

    func windowWillClose(_ n: Notification) {
        savePosition()
        saveVolume()
        player.pause()
        unload()
        rateObs = nil
        frameObs = nil
        osdHide?.cancel()
        titleHide?.cancel()
        sade.closed(self)
    }

    // MARK: Altyazı

    func loadSubtitles(_ url: URL) {
        guard let data = try? Data(contentsOf: url) else { return }
        let new = parseSubtitles(decodeText(data))
        guard !new.isEmpty else { show("Altyazı okunamadı"); return }
        if let g = legible { player.currentItem?.select(nil, in: g) }
        looseSubID = nil
        setCues(new, name: url.lastPathComponent)
    }

    func setCues(_ new: [Cue], name: String) {
        clearSubtitles()
        cues = new
        subName = name
        guard !new.isEmpty else { return }
        applySubSize()
        subObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 5), queue: .main) { [weak self] t in
            self?.refreshSubtitle(t.seconds)
        }
    }

    func refreshSubtitle(_ t: Double) {
        let s = cueText(cues, at: t - subDelay)
        if subLabel.stringValue != s { subLabel.stringValue = s; subBox.isHidden = s.isEmpty }
    }

    func clearSubtitles() {
        if let o = subObserver { player.removeTimeObserver(o) }
        subObserver = nil
        cues = []
        subDelay = 0
        subLabel.stringValue = ""
        subBox.isHidden = true
    }

    // MARK: Klavye

    func handleKey(_ e: NSEvent) -> Bool {
        guard e.window === window, window.attachedSheet == nil,
              e.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        switch e.keyCode {
        case 49: togglePlay()   // boşluk
        case 123: seek(by: e.modifierFlags.contains(.shift) ? -30 : -5)
        case 124: seek(by: e.modifierFlags.contains(.shift) ? 30 : 5)
        case 126: changeVolume(0.05)
        case 125: changeVolume(-0.05)
        case 51, 117: return removeSelected()
        case 36, 76: guard window.firstResponder === table, table.selectedRow >= 0 else { return false }; play(table.selectedRow)
        case 53 where window.styleMask.contains(.fullScreen): window.toggleFullScreen(nil)
        default:
            switch e.charactersIgnoringModifiers?.lowercased() {
            case "f": window.toggleFullScreen(nil)
            case "m": player.isMuted.toggle(); show(player.isMuted ? "Ses kapalı" : "Ses açık")
            case "n": play(index + 1)
            case "p": play(index - 1)
            case "l": toggleList()
            case "s": screenshot()
            case "r": abLoop()
            case "a": cycleAudio()
            case "g": subEarlier()
            case "h": subLater()
            case "x": setSpeed(player.defaultRate - 0.1)
            case "c": setSpeed(player.defaultRate + 0.1)
            case "z": setSpeed(1)
            case ",": stepBack()
            case ".": stepForward()
            default: return false
            }
        }
        return true
    }

    // MARK: Liste

    var listWidth: CGFloat { 240 }

    func reloadList() {
        table.reloadData()
        listButton.isHidden = playlist.isEmpty
        guard playlist.indices.contains(index) else { return }
        table.selectRowIndexes([index], byExtendingSelection: false)
        table.scrollRowToVisible(index)
    }

    /// Liste açılınca pencere yana büyür, video küçülmez.
    func setList(hidden: Bool) {
        guard listScroll.isHidden != hidden else { return }
        listScroll.isHidden = hidden
        paintListButton()
        guard !window.styleMask.contains(.fullScreen) else { return }
        window.resizeIncrements = NSSize(width: 1, height: 1)
        var f = window.frame
        f.size.width += hidden ? -listWidth : listWidth
        if let vis = window.screen?.visibleFrame { f.size.width = min(f.width, vis.width); f.origin.x = max(vis.minX, min(f.minX, vis.maxX - f.width)) }
        window.setFrame(f, display: true)
        lockAspect()
    }

    func numberOfRows(in t: NSTableView) -> Int { playlist.count }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
        let f = NSTextField(labelWithString: playlist[row].lastPathComponent)
        f.lineBreakMode = .byTruncatingMiddle
        f.font = .systemFont(ofSize: 12, weight: row == index ? .bold : .regular)
        f.toolTip = playlist[row].lastPathComponent
        return f
    }
    @objc func playClicked() { if table.clickedRow >= 0 { play(table.clickedRow) } }

    // MARK: Menü

    @objc func addPanel() { if let u = Self.chooseMedia() { open(u, append: true) } }
    static func chooseMedia() -> [URL]? {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = true
        p.allowedContentTypes = [.movie, .audio, .folder]
            + (otherExts.union(subtitleExts)).sorted().compactMap { UTType(filenameExtension: $0) }
        return p.runModal() == .OK ? p.urls : nil
    }
    @objc func subtitlePanel() {
        let p = NSOpenPanel()
        p.allowedContentTypes = subtitleExts.sorted().compactMap { UTType(filenameExtension: $0) }
        if p.runModal() == .OK, let u = p.url { loadSubtitles(u) }
    }
    @objc func toggleList() { setList(hidden: !listScroll.isHidden) }
    @objc func toggleFloat() { window.level = window.level == .floating ? .normal : .floating }
    @objc func speedItem(_ s: NSMenuItem) { setSpeed(Float(s.tag) / 100) }
    @objc func nextItem() { play(index + 1) }
    @objc func prevItem() { play(index - 1) }

    func validateMenuItem(_ m: NSMenuItem) -> Bool {
        switch m.action {
        case #selector(speedItem(_:)): m.state = Int((player.defaultRate * 100).rounded()) == m.tag ? .on : .off
        case #selector(toggleFloat): m.state = window.level == .floating ? .on : .off
        case #selector(toggleList): m.state = listScroll.isHidden ? .off : .on
        case #selector(setLoop(_:)): m.state = loop.rawValue == m.tag ? .on : .off
        case #selector(abLoop): m.state = abObserver != nil ? .on : abStart != nil ? .mixed : .off
        case #selector(mirror): m.state = flipped ? .on : .off
        case #selector(toggleFill): m.state = playerView.videoGravity == .resizeAspect ? .off : .on
        case #selector(screenshot), #selector(rotate), #selector(goToTime), #selector(stepForward), #selector(stepBack): return player.currentItem != nil
        case #selector(nextItem): return index + 1 < playlist.count
        case #selector(prevItem): return index > 0
        default: break
        }
        return true
    }
}

// Apple'ın açamadığı kapları (mkv, avi, ts, webm…) geçici bir mp4'e çevirir.
// Görüntü H.264/HEVC ise olduğu gibi kopyalanır (saniyeler sürer, kalite kaybı yok);
// değilse donanım kodlayıcıyla H.264'e çevrilir. Geçici dosya video kapanınca silinir.

import Foundation
import VideoToolbox

struct MediaInfo {
    struct Stream { let index: Int; let type: String; let codec: String; let pixFmt: String; let cover: Bool; let channels: Int }
    let duration: Double
    let streams: [Stream]
}

final class Converter {
    enum Outcome { case done(URL, copiedVideo: Bool), cancelled, failed(String) }

    static let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent((Bundle.main.bundleIdentifier ?? "com.local.sade") + "/donusen")
    static func tool(_ name: String) -> String? {
        ["/opt/homebrew/bin/", "/usr/local/bin/"].map { $0 + name }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    static var available: Bool { tool("ffmpeg") != nil && tool("ffprobe") != nil }
    static func clearCache() { try? FileManager.default.removeItem(at: cacheDir) }

    // Dosya dışında hiçbir protokol yok: bozuk ya da kötü niyetli bir video ağa çıkamasın
    private static let safeInput = ["-protocol_whitelist", "file"]

    private var process: Process?
    private var cancelled = false
    private var output: URL?
    private let lock = NSLock()

    static func probe(_ url: URL) -> MediaInfo? {
        guard let path = tool("ffprobe") else { return nil }
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["-v", "error"] + safeInput + ["-show_streams", "-show_format", "-of", "json", "file:" + url.path]
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = j["streams"] as? [[String: Any]] else { return nil }
        let streams = list.map { s in
            MediaInfo.Stream(index: s["index"] as? Int ?? 0, type: s["codec_type"] as? String ?? "",
                             codec: s["codec_name"] as? String ?? "", pixFmt: s["pix_fmt"] as? String ?? "",
                             cover: ((s["disposition"] as? [String: Any])?["attached_pic"] as? Int) == 1,
                             channels: s["channels"] as? Int ?? 2)
        }
        let dur = Double((j["format"] as? [String: Any])?["duration"] as? String ?? "") ?? 0
        return MediaInfo(duration: dur, streams: streams)
    }

    static func canCopyVideo(_ s: MediaInfo.Stream) -> Bool {
        switch s.codec {
        case "h264": return ["yuv420p", "yuvj420p"].contains(s.pixFmt)      // 10 bit H.264'ü donanım çözemez
        case "hevc": return ["yuv420p", "yuvj420p", "yuv420p10le"].contains(s.pixFmt)
        case "av1": return VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
        default: return false
        }
    }

    static func arguments(_ url: URL, _ info: MediaInfo, to out: URL, forceEncode: Bool) -> (args: [String], copied: Bool)? {
        let video = info.streams.first { $0.type == "video" && !$0.cover }
        let audio = info.streams.filter { $0.type == "audio" }
        guard video != nil || !audio.isEmpty else { return nil }
        var a = ["-nostdin", "-v", "error", "-y", "-fflags", "+genpts"] + safeInput + ["-i", "file:" + url.path]
        var copied = true
        if let v = video {
            a += ["-map", "0:\(v.index)"]
            copied = canCopyVideo(v) && !forceEncode
            if copied {
                a += ["-c:v", "copy"]
                if v.codec == "hevc" { a += ["-tag:v", "hvc1"] }
            } else {
                a += ["-c:v", "h264_videotoolbox", "-allow_sw", "1", "-q:v", "65", "-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2,format=nv12"]
            }
        }
        for (n, s) in audio.enumerated() {
            a += ["-map", "0:\(s.index)"]
            // mp3 ve flac mp4 içinde Apple'da çalmıyor. aac_at, ffmpeg'in kendi aac'ından ~7 kat hızlı
            if ["aac", "ac3", "eac3", "alac", "opus"].contains(s.codec) { a += ["-c:a:\(n)", "copy"]; continue }
            a += ["-c:a:\(n)", "aac_at", "-b:a:\(n)", s.channels > 2 ? "384k" : "256k"]
            if s.channels > 6 { a += ["-ac:a:\(n)", "6"] }
        }
        // Metin altyazılar gömülü gelir; resim tabanlı olanlar (PGS, VobSub) mp4'e giremez
        for s in info.streams where s.type == "subtitle" && ["subrip", "ass", "ssa", "webvtt", "mov_text", "text"].contains(s.codec) {
            a += ["-map", "0:\(s.index)"]
        }
        a += ["-c:s", "mov_text", "-max_muxing_queue_size", "4096", "-progress", "pipe:1", "-f", "mp4", "file:" + out.path]
        return (a, copied)
    }

    /// `progress` 0…1. Her iki geri çağrı da ana iş parçacığında gelir.
    func start(_ url: URL, forceEncode: Bool, progress: @escaping (Double, Bool) -> Void, done: @escaping (Outcome) -> Void) {
        func finish(_ o: Outcome) { DispatchQueue.main.async { done(o) } }
        DispatchQueue.global(qos: .userInitiated).async {
            guard let ff = Self.tool("ffmpeg") else { return finish(.failed("ffmpeg bulunamadı")) }
            guard let info = Self.probe(url) else { return finish(.failed("Dosya okunamadı")) }
            let fm = FileManager.default
            try? fm.createDirectory(at: Self.cacheDir, withIntermediateDirectories: true)
            let out = Self.cacheDir.appendingPathComponent(UUID().uuidString + ".mp4")
            guard let (args, copied) = Self.arguments(url, info, to: out, forceEncode: forceEncode) else { return finish(.failed("Dosyada görüntü ya da ses yok")) }

            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let free = (try? Self.cacheDir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0
            if free > 0, free < Int64(size) * (copied ? 1 : 3) + 2_000_000_000 { return finish(.failed("Diskte yeterli yer yok")) }

            let p = Process(), pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: ff)
            p.arguments = args
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            p.standardInput = FileHandle.nullDevice
            self.lock.lock()
            if self.cancelled { self.lock.unlock(); return finish(.cancelled) }
            self.output = out
            self.process = p
            let started = (try? p.run()) != nil
            self.lock.unlock()
            guard started else { return finish(.failed("ffmpeg başlatılamadı")) }

            DispatchQueue.main.async { progress(0, copied) }
            while true {
                let d = pipe.fileHandleForReading.availableData
                if d.isEmpty { break }
                for line in String(decoding: d, as: UTF8.self).split(separator: "\n") where line.hasPrefix("out_time_us=") {
                    if let us = Double(line.dropFirst(12)), info.duration > 0 {
                        let f = min(1, max(0, us / 1e6 / info.duration))
                        DispatchQueue.main.async { progress(f, copied) }
                    }
                }
            }
            p.waitUntilExit()
            self.lock.lock()
            let stop = self.cancelled
            self.lock.unlock()
            if stop || p.terminationStatus != 0 {
                try? fm.removeItem(at: out)
                return finish(stop ? .cancelled : .failed("Dönüştürme başarısız"))
            }
            finish(.done(out, copiedVideo: copied))
        }
    }

    /// Sürüyorsa durdurur, geçici dosyayı siler.
    func discard() {
        lock.lock()
        cancelled = true
        if let p = process, p.isRunning { p.terminate() }
        if let o = output { try? FileManager.default.removeItem(at: o) }
        lock.unlock()
    }
}

// Sade — az enerji ve bellek kullanan küçük video oynatıcı (AVFoundation, donanımsal çözme).
// Derleme: ./build.sh   ·   Test: build/SadeTest.app/Contents/MacOS/Sade --selftest video.mp4

import Cocoa

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
if let i = CommandLine.arguments.firstIndex(of: "--listbutton"), CommandLine.arguments.count > i + 2 {
    setvbuf(stdout, nil, _IONBF, 0)
    app.setActivationPolicy(.prohibited)    // ekranda ve Dock'ta hiçbir şey çıkmaz
    listButtonTest(CommandLine.arguments[i + 1], CommandLine.arguments[i + 2])
}
app.setActivationPolicy(.regular)
if let i = CommandLine.arguments.firstIndex(of: "--selftest"), CommandLine.arguments.count > i + 1 {
    let p = CommandLine.arguments[i + 1]
    setvbuf(stdout, nil, _IONBF, 0)
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { selftest(p, delegate.players[0]) }
}
if let i = CommandLine.arguments.firstIndex(of: "--formats") {
    let ps = Array(CommandLine.arguments[(i + 1)...])
    setvbuf(stdout, nil, _IONBF, 0)
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { formatTest(ps, delegate.players[0]) }
}
if let i = CommandLine.arguments.firstIndex(of: "--extras"), CommandLine.arguments.count > i + 2 {
    let p = CommandLine.arguments[i + 1], q = CommandLine.arguments[i + 2]
    setvbuf(stdout, nil, _IONBF, 0)
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Task { @MainActor in await extrasTest(p, q, delegate.players[0]) } }
}
if let i = CommandLine.arguments.firstIndex(of: "--loose"), CommandLine.arguments.count > i + 1 {
    let p = CommandLine.arguments[i + 1]
    setvbuf(stdout, nil, _IONBF, 0)
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Task { @MainActor in await looseTest(p, delegate.players[0]) } }
}
if let i = CommandLine.arguments.firstIndex(of: "--windows"), CommandLine.arguments.count > i + 2 {
    let p = CommandLine.arguments[i + 1], q = CommandLine.arguments[i + 2]
    setvbuf(stdout, nil, _IONBF, 0)
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Task { @MainActor in await windowsTest(p, q, delegate) } }
}
if CommandLine.arguments.contains("--watch") {
    setvbuf(stdout, nil, _IONBF, 0)
    Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in print(layerReport(delegate.players[0])) }
    DispatchQueue.main.async { delegate.players[0].forceHidden = true }        // video arkada açılıyor, 4. saniyede öne geliyor
    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { delegate.players[0].forceHidden = false; delegate.players[0].updateVideoTracks(); print("-- öne geldi") }
}
app.run()

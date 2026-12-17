// Uygulama simgesi: koyu zemin, sade bir oynat üçgeni. Kullanım: swift icon.swift klasör.iconset
import Cocoa
let dir = CommandLine.arguments[1]
try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
for (pt, k) in [16, 32, 128, 256, 512].flatMap({ [($0, 1), ($0, 2)] }) {
    let n = pt * k, s = CGFloat(n)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let box = NSBezierPath(roundedRect: NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8), xRadius: s * 0.18, yRadius: s * 0.18)
    NSGradient(starting: NSColor(red: 0.20, green: 0.24, blue: 0.30, alpha: 1), ending: NSColor(red: 0.07, green: 0.09, blue: 0.12, alpha: 1))!.draw(in: box, angle: -90)
    let t = NSBezierPath()
    t.move(to: NSPoint(x: s * 0.41, y: s * 0.33)); t.line(to: NSPoint(x: s * 0.41, y: s * 0.67)); t.line(to: NSPoint(x: s * 0.69, y: s * 0.5)); t.close()
    t.lineJoinStyle = .round; t.lineWidth = s * 0.05
    NSColor(red: 0.45, green: 0.90, blue: 0.70, alpha: 1).set(); t.fill(); t.stroke()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(dir)/icon_\(pt)x\(pt)\(k == 2 ? "@2x" : "").png"))
}

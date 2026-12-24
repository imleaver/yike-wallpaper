// Draws the app icon into an .iconset folder.
import AppKit
let dir = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
for pt in [16, 32, 128, 256, 512] { for scale in [1, 2] {
    let n = pt * scale, s = CGFloat(n)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let box = NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8)
    NSGradient(starting: NSColor(red: 1, green: 0.72, blue: 0.42, alpha: 1), ending: NSColor(red: 0.93, green: 0.38, blue: 0.45, alpha: 1))!
        .draw(in: NSBezierPath(roundedRect: box, xRadius: s * 0.18, yRadius: s * 0.18), angle: -70)
    let sym = NSImage(systemSymbolName: "photo.on.rectangle.angled", accessibilityDescription: nil)!
        .withSymbolConfiguration(.init(pointSize: s * 0.36, weight: .medium).applying(.init(paletteColors: [.white])))!
    sym.draw(in: NSRect(x: s / 2 - sym.size.width / 2, y: s / 2 - sym.size.height / 2, width: sym.size.width, height: sym.size.height))
    try rep.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent("icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"))
} }

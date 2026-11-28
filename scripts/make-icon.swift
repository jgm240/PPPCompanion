// Draws PPPCompanion's icon (a photo coming out of a small printer) into an .iconset folder.
// Usage: swift scripts/make-icon.swift <out.iconset>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let k = CGFloat(px) / 1024
    func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect { NSRect(x: x * k, y: (1024 - y - h) * k, width: w * k, height: h * k) }

    // tile with macOS's usual margin
    let tile = NSBezierPath(roundedRect: r(100, 100, 824, 824), xRadius: 185 * k, yRadius: 185 * k)
    NSGradient(starting: NSColor(red: 1.0, green: 0.52, blue: 0.30, alpha: 1), ending: NSColor(red: 0.86, green: 0.33, blue: 0.20, alpha: 1))!
        .draw(in: tile, angle: -90)

    let cream = NSColor(red: 0.99, green: 0.97, blue: 0.93, alpha: 1)
    // the photo
    let shadow = NSShadow()
    shadow.shadowBlurRadius = 18 * k
    shadow.shadowOffset = NSSize(width: 0, height: -6 * k)
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
    NSGraphicsContext.saveGraphicsState()
    shadow.set()
    cream.setFill()
    NSBezierPath(roundedRect: r(330, 190, 364, 400), xRadius: 14 * k, yRadius: 14 * k).fill()
    NSGraphicsContext.restoreGraphicsState()
    NSColor(red: 0.35, green: 0.62, blue: 0.86, alpha: 1).setFill()
    NSBezierPath(rect: r(358, 218, 308, 300)).fill()
    NSColor(red: 1.0, green: 0.80, blue: 0.25, alpha: 1).setFill()
    NSBezierPath(ovalIn: r(580, 250, 56, 56)).fill()
    NSColor(red: 0.30, green: 0.62, blue: 0.36, alpha: 1).setFill()
    let hill = NSBezierPath()
    hill.move(to: NSPoint(x: 358 * k, y: (1024 - 518) * k))
    hill.line(to: NSPoint(x: 470 * k, y: (1024 - 380) * k))
    hill.line(to: NSPoint(x: 560 * k, y: (1024 - 460) * k))
    hill.line(to: NSPoint(x: 610 * k, y: (1024 - 420) * k))
    hill.line(to: NSPoint(x: 666 * k, y: (1024 - 480) * k))
    hill.line(to: NSPoint(x: 666 * k, y: (1024 - 518) * k))
    hill.close()
    hill.fill()

    // the printer
    NSGraphicsContext.saveGraphicsState()
    shadow.set()
    cream.setFill()
    NSBezierPath(roundedRect: r(230, 540, 564, 300), xRadius: 70 * k, yRadius: 70 * k).fill()
    NSGraphicsContext.restoreGraphicsState()
    NSColor(red: 0.45, green: 0.22, blue: 0.14, alpha: 1).setFill()
    NSBezierPath(roundedRect: r(310, 572, 404, 26), xRadius: 13 * k, yRadius: 13 * k).fill()
    NSColor(red: 0.30, green: 0.75, blue: 0.45, alpha: 1).setFill()
    NSBezierPath(ovalIn: r(690, 760, 40, 40)).fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                   ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! draw(px).write(to: out.appendingPathComponent("icon_\(name).png"))
}

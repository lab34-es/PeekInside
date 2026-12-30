import AppKit

// Render a branching process tree at each native macOS icon resolution.
func block(_ kind: String, _ bytes: Data) -> Data {
    var length = UInt32(bytes.count + 8).bigEndian
    return Data(kind.utf8) + withUnsafeBytes(of: &length) { Data($0) } + bytes
}
var icons = Data()
let formats = [["icp4", "ic11"], ["icp5", "ic12"], ["ic07", "ic13"], ["ic08", "ic14"], ["ic09", "ic10"]]
for (index, size) in [16, 32, 128, 256, 512].enumerated() {
    for scale in [1, 2] {
        let pixels = scale * size
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0)!
        let context = NSGraphicsContext(bitmapImageRep: image)!
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: CGFloat(pixels)/1024, y: CGFloat(pixels)/1024)
        let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824),
                                xRadius: 186, yRadius: 186)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowOffset = NSSize(width: 0, height: -15)
        shadow.shadowBlurRadius = 30
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
        shadow.set()
        NSColor.systemBlue.setFill()
        tile.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGradient(colors: [NSColor(srgbRed: 0.06, green: 0.76, blue: 1, alpha: 1),
                            NSColor(srgbRed: 0.03, green: 0.39, blue: 0.94, alpha: 1),
                            NSColor(srgbRed: 0.12, green: 0.17, blue: 0.66, alpha: 1)])!.draw(in: tile, angle: -70)
        NSColor.white.withAlphaComponent(0.4).setStroke()
        tile.lineWidth = 5
        tile.stroke()
        NSColor.white.set()
        let branches = NSBezierPath()
        branches.lineWidth = 52
        branches.lineCapStyle = .round
        branches.move(to: NSPoint(x: 345, y: 713))
        branches.line(to: NSPoint(x: 345, y: 410))
        branches.curve(to: NSPoint(x: 467, y: 288), controlPoint1: NSPoint(x: 345, y: 333),
                       controlPoint2: NSPoint(x: 393, y: 288))
        branches.line(to: NSPoint(x: 664, y: 288))
        branches.move(to: NSPoint(x: 345, y: 520))
        branches.line(to: NSPoint(x: 664, y: 520))
        branches.stroke()
        for (x,y) in [(345,719),(672,520),(672,288)] {
            let frame = NSRect(x: x-92, y: y-92, width: 184, height: 184)
            NSColor.white.setFill()
            NSBezierPath(ovalIn: frame).fill()
            NSColor(srgbRed: 0.06, green: 0.36, blue: 0.87, alpha: 1).setFill()
            NSBezierPath(ovalIn: frame.insetBy(dx: 50, dy: 50)).fill()
        }
        let png = image.representation(using: .png, properties: [:])!
        icons += block(formats[index][scale-1], png)
    }
}
try block("icns", icons).write(to: URL(fileURLWithPath: ".build/AppIcon.icns"))

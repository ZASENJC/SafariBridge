import AppKit

let dir = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let n = size * scale
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let t = NSAffineTransform()
        t.scale(by: CGFloat(n) / 1024)
        t.concat()
        let path = NSBezierPath(
            roundedRect: NSRect(x: 86, y: 86, width: 852, height: 852), xRadius: 198, yRadius: 198)
        let navy = NSColor(srgbRed: 0.04, green: 0.19, blue: 0.49, alpha: 1)
        let sea = NSColor(srgbRed: 0.12, green: 0.63, blue: 0.94, alpha: 1)
        NSGradient(starting: navy, ending: sea)!.draw(in: path, angle: 64)
        for side in 0...1 {
            let p = NSBezierPath()
            func xy(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
                side == 0 ? NSPoint(x: x, y: y) : NSPoint(x: 1024 - x, y: 1024 - y)
            }
            p.move(to: xy(253, 514))
            p.curve(to: xy(466, 691), controlPoint1: xy(262, 614), controlPoint2: xy(360, 691))
            p.line(to: xy(719, 691))
            p.move(to: xy(610, 797))
            p.line(to: xy(722, 691))
            p.line(to: xy(610, 581))
            p.lineWidth = 78
            p.lineJoinStyle = .round
            p.lineCapStyle = .round
            (side == 0 ? NSColor.white : NSColor(srgbRed: 0.42, green: 1, blue: 0.86, alpha: 1)).setStroke()
            p.stroke()
        }
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 1 ? "" : "@2x"
        try bitmap.representation(using: .png, properties: [:])!.write(
            to: dir.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}

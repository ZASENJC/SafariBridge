import AppKit

// Finder owns both draggable icons and their labels. Draw just the instructions
// and direction cue, keeping the icon coordinates in settings.py unobstructed.
let directory = URL(fileURLWithPath: CommandLine.arguments[1])
let version = CommandLine.arguments[2]
let ink = NSColor(srgbRed: 0.07, green: 0.15, blue: 0.30, alpha: 1)
let blue = NSColor(srgbRed: 0.10, green: 0.38, blue: 0.90, alpha: 1)

func label(_ text: String, y: CGFloat, size: CGFloat, weight: NSFont.Weight, color: NSColor) {
    let value = NSAttributedString(
        string: text,
        attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color])
    value.draw(at: NSPoint(x: (600 - value.size().width) / 2, y: y))
}

for scale in [1, 2] {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 600 * scale, pixelsHigh: 350 * scale,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let matrix = NSAffineTransform()
    matrix.scale(by: CGFloat(scale))
    matrix.concat()
    let frame = NSRect(x: 0, y: 0, width: 600, height: 350)
    let sky = NSColor(srgbRed: 0.89, green: 0.94, blue: 1, alpha: 1)
    let mint = NSColor(srgbRed: 0.89, green: 0.98, blue: 0.97, alpha: 1)
    NSGradient(colors: [sky, NSColor(white: 0.99, alpha: 1), mint])!.draw(in: frame, angle: 24)
    label("SafariBridge", y: 279, size: 29, weight: .bold, color: ink)
    label("将左侧图标拖入「应用程序」", y: 247, size: 15, weight: .medium, color: ink.withAlphaComponent(0.78))
    label(
        "v" + version + "   ·   Universal", y: 24, size: 12, weight: .medium,
        color: ink.withAlphaComponent(0.55))
    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 278, y: 159))
    arrow.line(to: NSPoint(x: 322, y: 159))
    arrow.move(to: NSPoint(x: 309, y: 172))
    arrow.line(to: NSPoint(x: 322, y: 159))
    arrow.line(to: NSPoint(x: 309, y: 146))
    arrow.lineWidth = 4.5
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    blue.setStroke()
    arrow.stroke()
    NSGraphicsContext.restoreGraphicsState()
    let name = scale == 1 ? "install.png" : "install@2x.png"
    try bitmap.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(name))
}

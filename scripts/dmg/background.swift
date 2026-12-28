// Draws the picture behind the icons in the disk image's window, at one and
// two pixels a point: swift scripts/dmg/background.swift scripts/dmg/background.tiff
import AppKit

let size = NSSize(width: 660, height: 420)
let crimson = NSColor(srgbRed: 0.66, green: 0.09, blue: 0.14, alpha: 1)

func draw() {
    NSGradient(colors: [
        NSColor(srgbRed: 0.985, green: 0.972, blue: 0.950, alpha: 1),
        NSColor(srgbRed: 0.945, green: 0.915, blue: 0.870, alpha: 1),
    ])!.draw(in: NSRect(origin: .zero, size: size), angle: -90)
    // A lamp's light, from behind the app's icon.
    NSGradient(colors: [
        NSColor(srgbRed: 1, green: 0.86, blue: 0.60, alpha: 0.55),
        NSColor(srgbRed: 1, green: 0.86, blue: 0.60, alpha: 0),
    ])!.draw(fromCenter: NSPoint(x: 180, y: 232), radius: 0, toCenter: NSPoint(x: 180, y: 232), radius: 190)

    // From the app to Applications, at the icons' middle.
    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 284, y: 232)); arrow.line(to: NSPoint(x: 374, y: 232))
    arrow.move(to: NSPoint(x: 354, y: 251)); arrow.line(to: NSPoint(x: 375, y: 232)); arrow.line(to: NSPoint(x: 354, y: 213))
    arrow.lineWidth = 5; arrow.lineCapStyle = .round; arrow.lineJoinStyle = .round
    crimson.withAlphaComponent(0.85).setStroke(); arrow.stroke()

    let centred = NSMutableParagraphStyle(); centred.alignment = .center
    let serif = NSFont.systemFont(ofSize: 21, weight: .medium).fontDescriptor.withDesign(.serif)!
    ("Drag Lamp Bible to Applications" as NSString).draw(
        in: NSRect(x: 0, y: 48, width: size.width, height: 32),
        withAttributes: [
            .font: NSFont(descriptor: serif, size: 21)!, .paragraphStyle: centred,
            .foregroundColor: NSColor(srgbRed: 0.24, green: 0.18, blue: 0.15, alpha: 1),
        ])
}

let image = NSImage(size: size)
for scale in [1, 2] {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!.retagging(with: .sRGB)!
    rep.size = size
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw()
    NSGraphicsContext.current?.flushGraphics()
    image.addRepresentation(rep)
}
let tiff = image.tiffRepresentation(using: .lzw, factor: 0)!
try tiff.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))

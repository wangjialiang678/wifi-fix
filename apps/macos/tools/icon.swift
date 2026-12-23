import AppKit

// Draw every icon size independently so the arcs stay sharp at menu scale.
let directory = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext(bitmapImageRep: bitmap)!
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: CGFloat(pixels)/1024, y: CGFloat(pixels)/1024)
        let tile = NSBezierPath(roundedRect: NSRect(x: 72, y: 72, width: 880, height: 880),
                                xRadius: 196, yRadius: 196)
        NSColor(srgbRed: 0.01, green: 0.43, blue: 0.42, alpha: 1).setFill()
        tile.fill()
        NSColor.white.setStroke()
        for radius in [335, 490] {
            let path = NSBezierPath()
            path.appendArc(withCenter: NSPoint(x: 512, y: 258), radius: CGFloat(radius),
                           startAngle: 52, endAngle: 128)
            path.lineWidth = 75
            path.lineCapStyle = .round
            path.stroke()
        }
        let check = NSBezierPath()
        check.move(to: NSPoint(x: 409, y: 360))
        check.line(to: NSPoint(x: 486, y: 283))
        check.line(to: NSPoint(x: 626, y: 428))
        check.lineCapStyle = .round
        check.lineJoinStyle = .round
        check.lineWidth = 75
        NSColor(srgbRed: 0.75, green: 1, blue: 0.78, alpha: 1).setStroke()
        check.stroke()
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(name))
    }
}

import AppKit

// Draw the open-book mark at each native icon size.
func icon(_ size: Int) throws -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let g = NSGraphicsContext.current!.cgContext
    let factor = CGFloat(size) / 1024
    g.scaleBy(x: factor, y: factor)
    let tile = NSBezierPath(roundedRect: NSRect(x: 101, y: 101, width: 822, height: 822), xRadius: 189, yRadius: 189)
    g.saveGState()
    g.setShadow(offset: CGSize(width: 0, height: -12 * factor), blur: 21 * factor,
                color: NSColor.black.withAlphaComponent(0.27).cgColor)
    NSColor.black.setFill()
    tile.fill()
    g.restoreGState()
    NSGradient(starting: NSColor(srgbRed: 0.93, green: 0.52, blue: 0.30, alpha: 1),
               ending: NSColor(srgbRed: 0.66, green: 0.23, blue: 0.13, alpha: 1))!.draw(in: tile, angle: -65)
    for mirror in [false, true] {
        g.saveGState()
        if mirror { g.translateBy(x: 1024, y: 0); g.scaleBy(x: -1, y: 1) }
        let page = NSBezierPath()
        page.move(to: NSPoint(x: 226, y: 697))
        page.curve(to: NSPoint(x: 490, y: 649), controlPoint1: NSPoint(x: 311, y: 729), controlPoint2: NSPoint(x: 442, y: 697))
        page.line(to: NSPoint(x: 490, y: 299))
        page.curve(to: NSPoint(x: 226, y: 347), controlPoint1: NSPoint(x: 403, y: 350), controlPoint2: NSPoint(x: 297, y: 366))
        page.close()
        NSColor(srgbRed: 1, green: 0.98, blue: 0.92, alpha: 1).setFill()
        page.fill()
        page.lineWidth = 16
        page.lineJoinStyle = .round
        NSColor(srgbRed: 1, green: 0.98, blue: 0.92, alpha: 1).setStroke()
        page.stroke()
        g.restoreGState()
    }
    let ribbon = NSBezierPath()
    ribbon.move(to: NSPoint(x: 616, y: 703))
    for point in [NSPoint(x: 616, y: 492), NSPoint(x: 661, y: 530), NSPoint(x: 706, y: 492),
                  NSPoint(x: 706, y: 714)] { ribbon.line(to: point) }
    ribbon.close()
    NSColor(srgbRed: 0.23, green: 0.16, blue: 0.16, alpha: 1).setFill()
    ribbon.fill()
    return bitmap.representation(using: .png, properties: [:])!
}

let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let file = "icon_\(size)x\(size)" + (scale == 1 ? "" : "@2x") + ".png"
        try icon(size * scale).write(to: folder.appendingPathComponent(file))
    }
}

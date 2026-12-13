import AppKit

// Usage: icon-renderer <output.iconset> [preview.png]

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func rounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
}

func withShadow(_ side: CGFloat, alpha: CGFloat, y: CGFloat, blur: CGFloat, _ draw: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(alpha)
    shadow.shadowOffset = NSSize(width: 0, height: -y * side / 1024)
    shadow.shadowBlurRadius = blur * side / 1024
    shadow.set()
    draw()
    NSGraphicsContext.restoreGraphicsState()
}

/// Draws the icon on a 1024-unit canvas scaled to `side` pixels:
/// three calendar pages stacked slightly offset (one per account), the front one with a red header
/// and a grid of day cells, some tinted in different calendar colours.
func drawIcon(side: CGFloat) {
    let transform = NSAffineTransform()
    transform.scale(by: side / 1024)
    transform.concat()

    // Body.
    let body = rounded(100, 100, 824, 824, 185)
    withShadow(side, alpha: 0.3, y: 10, blur: 24) { color(0x2A4FA8).setFill(); body.fill() }
    NSGradient(starting: color(0x5B8CF5), ending: color(0x2A4FB0))!.draw(in: body, angle: -90)

    // Back pages, one per extra account.
    for (index, tint) in [(0, UInt32(0xFFB347)), (1, UInt32(0x6FD18C))] {
        let offset = CGFloat(2 - index) * 34
        let page = rounded(220 + offset, 230 + offset, 560, 520, 56)
        withShadow(side, alpha: 0.25, y: 6, blur: 14) { color(tint).setFill(); page.fill() }
    }

    // Front page.
    let page = rounded(220, 230, 560, 520, 56)
    withShadow(side, alpha: 0.3, y: 10, blur: 22) { color(0xF2F4F8).setFill(); page.fill() }
    NSGradient(starting: color(0xFFFFFF), ending: color(0xE4E8F0))!.draw(in: page, angle: -90)

    // Red header with binding rings.
    NSGraphicsContext.saveGraphicsState()
    page.addClip()
    NSGradient(starting: color(0xFF5E57), ending: color(0xE0302A))!.draw(in: NSRect(x: 220, y: 630, width: 560, height: 120), angle: -90)
    NSGraphicsContext.restoreGraphicsState()
    for x in [CGFloat(340), 660] {
        withShadow(side, alpha: 0.25, y: 4, blur: 6) { color(0xC9CED8).setFill(); rounded(x - 18, 700, 36, 90, 18).fill() }
    }

    // Day cells: 5 columns × 3 rows, a few coloured as events from different calendars.
    let colours: [Int: UInt32] = [1: 0x4F86F7, 5: 0xFF9F2E, 8: 0x34C76F, 12: 0xB36BF2]
    let cellW: CGFloat = 72, cellH: CGFloat = 92, gapX: CGFloat = 24, gapY: CGFloat = 26
    for row in 0..<3 {
        for column in 0..<5 {
            let index = row * 5 + column
            let x = 268 + CGFloat(column) * (cellW + gapX)
            let y = 552 - CGFloat(row) * (cellH + gapY) - cellH + 40
            let cell = rounded(x, y, cellW, cellH, 16)
            if let tint = colours[index] {
                color(tint).setFill()
            } else {
                color(0xD3D9E4).setFill()
            }
            cell.fill()
        }
    }
}

func renderPNG(pixels: Int, to url: URL) throws {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    drawIcon(side: CGFloat(pixels))
    NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using: .png, properties: [:])!.write(to: url)
}

let args = CommandLine.arguments
guard args.count >= 2 else {
    FileHandle.standardError.write("usage: icon-renderer <output.iconset> [preview.png]\n".data(using: .utf8)!)
    exit(2)
}
let out = URL(fileURLWithPath: args[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for factor in [1, 2] {
        let name = factor == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
        try renderPNG(pixels: points * factor, to: out.appendingPathComponent(name))
    }
}
if args.count >= 3 {
    try renderPNG(pixels: 512, to: URL(fileURLWithPath: args[2]))
}

// Renders the MacSync app icon. Usage: swift scripts/make_icon.swift <out.iconset dir>
import AppKit

func C(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: a)
}
let cyan = C(0x00F0FF), magenta = C(0xFF2BD6), yellow = C(0xFCEE0A)

func glow(_ color: NSColor, blur: CGFloat = 50, _ body: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    let sh = NSShadow()
    sh.shadowColor = color.withAlphaComponent(0.95)
    sh.shadowBlurRadius = blur
    sh.shadowOffset = .zero
    sh.set()
    body()
    NSGraphicsContext.restoreGraphicsState()
}

func syncArc(center c: CGPoint, r: CGFloat, from s: CGFloat, to e: CGFloat, color: NSColor) {
    let arc = NSBezierPath()
    arc.appendArc(withCenter: c, radius: r, startAngle: s, endAngle: e, clockwise: true)
    arc.lineCapStyle = .round
    let th = e * .pi / 180
    let p = CGPoint(x: c.x + r * cos(th), y: c.y + r * sin(th))
    let d = CGPoint(x: sin(th), y: -cos(th))           // clockwise tangent
    let n = CGPoint(x: cos(th), y: sin(th))            // radial
    let head = NSBezierPath()
    head.move(to: CGPoint(x: p.x + d.x * 110, y: p.y + d.y * 110))
    head.line(to: CGPoint(x: p.x + n.x * 95, y: p.y + n.y * 95))
    head.line(to: CGPoint(x: p.x - n.x * 95, y: p.y - n.y * 95))
    head.close()
    head.lineJoinStyle = .round

    glow(color) {
        color.setStroke(); arc.lineWidth = 60; arc.stroke()
        color.setFill(); head.fill()
    }
    let core = color.blended(withFraction: 0.65, of: .white) ?? .white
    core.setStroke(); arc.lineWidth = 16; arc.stroke()
}

func drawIcon() {
    let body = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)

    // macOS-style drop shadow
    NSGraphicsContext.saveGraphicsState()
    let ds = NSShadow()
    ds.shadowColor = NSColor.black.withAlphaComponent(0.55)
    ds.shadowBlurRadius = 28
    ds.shadowOffset = NSSize(width: 0, height: -14)
    ds.set()
    C(0x0b0720).setFill(); body.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.saveGraphicsState()
    body.addClip()
    NSGradient(colors: [C(0x0b0720), C(0x2a0a45)])!.draw(in: body, angle: -55)
    NSGradient(colors: [magenta.withAlphaComponent(0.38), magenta.withAlphaComponent(0)])!
        .draw(fromCenter: CGPoint(x: 880, y: 880), radius: 0, toCenter: CGPoint(x: 880, y: 880), radius: 520, options: [])
    NSGradient(colors: [cyan.withAlphaComponent(0.32), cyan.withAlphaComponent(0)])!
        .draw(fromCenter: CGPoint(x: 140, y: 140), radius: 0, toCenter: CGPoint(x: 140, y: 140), radius: 520, options: [])

    let grid = NSBezierPath()
    var x: CGFloat = 100
    while x <= 924 { grid.move(to: CGPoint(x: x, y: 100)); grid.line(to: CGPoint(x: x, y: 924)); x += 48 }
    var y: CGFloat = 100
    while y <= 924 { grid.move(to: CGPoint(x: 100, y: y)); grid.line(to: CGPoint(x: 924, y: y)); y += 48 }
    grid.lineWidth = 2
    cyan.withAlphaComponent(0.08).setStroke(); grid.stroke()

    let c = CGPoint(x: 512, y: 512)
    C(0x04020c, 0.55).setFill()
    NSBezierPath(ovalIn: NSRect(x: c.x - 300, y: c.y - 300, width: 600, height: 600)).fill()

    syncArc(center: c, r: 235, from: 160, to: 25, color: cyan)
    syncArc(center: c, r: 235, from: 340, to: 205, color: magenta)

    // ">_" prompt
    let chevron = NSBezierPath()
    chevron.move(to: CGPoint(x: c.x - 95, y: c.y + 62))
    chevron.line(to: CGPoint(x: c.x - 30, y: c.y))
    chevron.line(to: CGPoint(x: c.x - 95, y: c.y - 62))
    let cursor = NSBezierPath()
    cursor.move(to: CGPoint(x: c.x + 5, y: c.y - 62))
    cursor.line(to: CGPoint(x: c.x + 95, y: c.y - 62))
    for p in [chevron, cursor] { p.lineWidth = 30; p.lineCapStyle = .round; p.lineJoinStyle = .round }
    glow(yellow, blur: 36) { yellow.setStroke(); chevron.stroke(); cursor.stroke() }

    // scanlines
    let scan = NSBezierPath()
    var sy: CGFloat = 100
    while sy <= 924 { scan.move(to: CGPoint(x: 100, y: sy)); scan.line(to: CGPoint(x: 924, y: sy)); sy += 10 }
    scan.lineWidth = 3
    NSColor.black.withAlphaComponent(0.09).setStroke(); scan.stroke()
    NSGraphicsContext.restoreGraphicsState()

    // neon rim
    let rim = NSBezierPath(roundedRect: NSRect(x: 106, y: 106, width: 812, height: 812), xRadius: 180, yRadius: 180)
    rim.lineWidth = 6
    glow(cyan, blur: 18) { cyan.withAlphaComponent(0.85).setStroke(); rim.stroke() }
}

func png(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let t = NSAffineTransform()
    t.scale(by: CGFloat(px) / 1024)
    t.concat()
    drawIcon()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

guard CommandLine.arguments.count > 1 else { print("usage: make_icon <out.iconset>"); exit(1) }
let out = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
let sizes: [(String, Int)] = [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64),
                              ("128x128", 128), ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512),
                              ("512x512", 512), ("512x512@2x", 1024)]
for (name, px) in sizes { try png(px).write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png")) }
print("wrote \(sizes.count) pngs to \(out)")

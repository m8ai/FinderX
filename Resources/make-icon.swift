// Zeichnet das App-Icon und erzeugt Resources/AppIcon.icns.
// Aufruf: swift Resources/make-icon.swift
import AppKit

func drawIcon(size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = size / 1024 // alles in 1024er-Koordinaten zeichnen

    func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
        NSRect(x: x * s, y: y * s, width: w * s, height: h * s)
    }
    func color(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: a)
    }

    // Hintergrund: abgerundetes Quadrat im macOS-Raster (824 px mit Rand), Blauverlauf
    let bg = NSBezierPath(roundedRect: rect(100, 100, 824, 824), xRadius: 185 * s, yRadius: 185 * s)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = color(0x000000, 0.35)
    shadow.shadowOffset = NSSize(width: 0, height: -12 * s)
    shadow.shadowBlurRadius = 24 * s
    shadow.set()
    color(0x1A5FD0).setFill()
    bg.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [color(0x4FA8FF), color(0x1F6FE0), color(0x1450B8)])!.draw(in: bg, angle: -90)

    // Rückwand des Ordners mit Reiter
    let back = NSBezierPath()
    back.move(to: NSPoint(x: 230 * s, y: 300 * s))
    back.line(to: NSPoint(x: 230 * s, y: 690 * s))
    back.appendArc(from: NSPoint(x: 230 * s, y: 730 * s), to: NSPoint(x: 270 * s, y: 730 * s), radius: 40 * s)
    back.line(to: NSPoint(x: 430 * s, y: 730 * s))
    back.line(to: NSPoint(x: 480 * s, y: 680 * s))
    back.line(to: NSPoint(x: 754 * s, y: 680 * s))
    back.appendArc(from: NSPoint(x: 794 * s, y: 680 * s), to: NSPoint(x: 794 * s, y: 640 * s), radius: 40 * s)
    back.line(to: NSPoint(x: 794 * s, y: 300 * s))
    back.close()
    NSGradient(colors: [color(0xE8A60C), color(0xD18A00)])!.draw(in: back, angle: -90)

    // Blatt Papier, das aus dem Ordner schaut
    let paper = NSBezierPath(roundedRect: rect(290, 420, 444, 250), xRadius: 18 * s, yRadius: 18 * s)
    color(0xFFFFFF, 0.95).setFill()
    paper.fill()

    // Vorderseite des Ordners
    let front = NSBezierPath(roundedRect: rect(210, 270, 604, 360), xRadius: 44 * s, yRadius: 44 * s)
    NSGraphicsContext.saveGraphicsState()
    let frontShadow = NSShadow()
    frontShadow.shadowColor = color(0x7A4A00, 0.35)
    frontShadow.shadowOffset = NSSize(width: 0, height: 8 * s)
    frontShadow.shadowBlurRadius = 18 * s
    frontShadow.set()
    color(0xFFC83D).setFill()
    front.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [color(0xFFD861), color(0xFFB81C)])!.draw(in: front, angle: -90)

    // Detailansicht-Linien auf der Vorderseite (Hinweis auf den Explorer)
    for (i, w) in [CGFloat(330), 260, 300].enumerated() {
        let y = 520 - CGFloat(i) * 72
        let dot = NSBezierPath(ovalIn: rect(300, y, 34, 34))
        color(0xFFFFFF, 0.9).setFill()
        dot.fill()
        let line = NSBezierPath(roundedRect: rect(356, y + 5, w, 24), xRadius: 12 * s, yRadius: 12 * s)
        line.fill()
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let base = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources")
let iconset = base.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = CGFloat(size * scale)
        let name = scale == 1 ? "icon_\(size)x\(size).png" : "icon_\(size)x\(size)@2x.png"
        let data = drawIcon(size: px).representation(using: .png, properties: [:])!
        try! data.write(to: iconset.appendingPathComponent(name))
    }
}
try! drawIcon(size: 1024).representation(using: .png, properties: [:])!
    .write(to: base.appendingPathComponent("AppIcon-preview.png"))
print("iconset geschrieben")

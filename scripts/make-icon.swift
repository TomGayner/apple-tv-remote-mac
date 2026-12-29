// Draws the app icon. Usage: swift scripts/make-icon.swift <output.iconset>
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func draw(_ pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let scale = CGFloat(pixels) / 1024
    NSGraphicsContext.current!.cgContext.scaleBy(x: scale, y: scale)

    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGradient(starting: NSColor(white: 0.30, alpha: 1), ending: NSColor(white: 0.10, alpha: 1))!.draw(in: tile, angle: -90)
    NSGradient(starting: NSColor(white: 0.96, alpha: 1), ending: NSColor(white: 0.78, alpha: 1))!
        .draw(in: NSBezierPath(roundedRect: NSRect(x: 382, y: 172, width: 260, height: 680), xRadius: 84, yRadius: 84), angle: -90)
    NSColor(white: 0.13, alpha: 1).setFill()
    let ring = NSBezierPath(ovalIn: NSRect(x: 412, y: 622, width: 200, height: 200))
    ring.append(NSBezierPath(ovalIn: NSRect(x: 460, y: 670, width: 104, height: 104)))
    ring.windingRule = .evenOdd
    ring.fill()
    for (x, y) in [(424, 510), (524, 510), (424, 410), (524, 410), (524, 340)] { NSBezierPath(ovalIn: NSRect(x: x, y: y, width: 76, height: 76)).fill() }
    NSBezierPath(rect: NSRect(x: 524, y: 378, width: 76, height: 70)).fill()
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: folder.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: folder.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}

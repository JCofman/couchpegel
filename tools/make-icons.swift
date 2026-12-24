import AppKit

// Zeichnet die Symbole aus Volumizer/Brand.swift. Aufruf über tools/make-icons.sh
@main struct MakeIcons {
    static func png(_ image: NSImage, _ px: Int, _ path: String) {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
        NSGraphicsContext.restoreGraphicsState()
        try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    }

    static func main() {
        let iconset = CommandLine.arguments[1], ext = CommandLine.arguments[2], docs = CommandLine.arguments[3]
        for s in [16, 32, 128, 256, 512] {
            for f in [1, 2] {
                let px = s * f
                png(Brand.tile(size: CGFloat(px), inset: 100.0 / 1024), px, "\(iconset)/icon_\(s)x\(s)\(f == 2 ? "@2x" : "").png")
            }
        }
        for px in [16, 32, 48, 128] { png(Brand.tile(size: CGFloat(px)), px, "\(ext)/icon-\(px).png") }
        png(Brand.tile(size: 256), 256, "\(docs)/icon.png")
        if CommandLine.arguments.count > 4 {   // Vorschau der Menüleisten-Symbole
            for (n, s) in [("off", Brand.MenuState.off), ("on", .on), ("ad", .adMuted)] {
                png(Brand.menuBarIcon(s), 40, "\(CommandLine.arguments[4])/menu-\(n).png")
            }
        }
    }
}

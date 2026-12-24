import SwiftUI
import AppKit

/// Aussehen der Marke an einer Stelle: Farben und das Sofa, dessen Lehne aus Lautstärke-Balken besteht.
/// App-Symbol und Symbole der Chrome-Erweiterung entstehen daraus mit `./tools/make-icons.sh`.
enum Brand {
    static let night = NSColor(srgbRed: 0x12/255, green: 0x29/255, blue: 0x5C/255, alpha: 1)     // #12295c
    static let sofa = NSColor(srgbRed: 0x4F/255, green: 0x8D/255, blue: 0xFF/255, alpha: 1)      // #4f8dff
    static let cushion = NSColor(srgbRed: 0xA9/255, green: 0xCB/255, blue: 0xFF/255, alpha: 1)   // #a9cbff

    /// Akzent in der Oberfläche: im hellen Menü dunkler, damit er lesbar bleibt.
    static let accent = Color(nsColor: NSColor(name: nil) { look in
        look.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? sofa : NSColor(srgbRed: 0x1F/255, green: 0x5F/255, blue: 0xD6/255, alpha: 1)       // #1f5fd6
    })

    enum MenuState { case off, on, adMuted }

    // Alle Maße in einem Feld von 100 × 100, y nach unten.
    private static func fill(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) {
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r).fill()
    }

    private static func drawSofa(back: NSColor, seat: NSColor) {
        back.setFill()
        for i in 0..<5 { fill(24.5 + CGFloat(i) * 10.6, 31, 8.6, 28, 2.6) }
        seat.setFill()
        fill(17, 76, 7, 10, 2.5); fill(76, 76, 7, 10, 2.5)          // Füße
        fill(6, 43, 16, 36, 7); fill(78, 43, 16, 36, 7)             // Armlehnen
        fill(24.5, 62, 51, 17, 4)                                   // Sitz
    }

    /// Farbiges Symbol auf Kachel. `inset`: Rand außen, den macOS bei App-Symbolen erwartet.
    static func tile(size: CGFloat, inset: CGFloat = 0) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            let side = rect.width * (1 - 2 * inset)
            let t = NSAffineTransform()
            t.translateX(by: rect.width * inset, yBy: rect.width * inset)
            t.scale(by: side / 100)
            t.concat()
            night.setFill()
            fill(0, 0, 100, 100, 22.5)
            let s = NSAffineTransform()
            s.translateX(by: 10, yBy: 3.2)
            s.scale(by: 0.8)
            s.concat()
            drawSofa(back: sofa, seat: cushion)
            return true
        }
    }

    /// Einfarbiges Menüleisten-Symbol; macOS färbt es passend. Vier statt fünf Balken, damit es klein scharf bleibt.
    static func menuBarIcon(_ state: MenuState, size: CGFloat = 20) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            let t = NSAffineTransform()
            t.scale(by: rect.width / 100)
            t.concat()
            NSColor.black.set()
            if state == .off {
                for (x, y, w, h, r) in [(25, 24, 50, 34, 9), (6, 42, 17, 34, 7), (77, 42, 17, 34, 7), (23, 58, 54, 18, 4)] as [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)] {
                    let p = NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
                    p.lineWidth = 6
                    p.stroke()
                }
                return true
            }
            for i in 0..<4 { fill(25 + CGFloat(i) * 14, 22, 8.5, 33, 3) }
            fill(3, 40, 17, 39, 7); fill(80, 40, 17, 39, 7)
            fill(25, 61, 50, 18, 4)
            if state == .adMuted {
                let line = NSBezierPath()
                line.move(to: NSPoint(x: 13, y: 9)); line.line(to: NSPoint(x: 87, y: 91))
                line.lineCapStyle = .round
                NSGraphicsContext.current?.compositingOperation = .clear
                line.lineWidth = 23; line.stroke()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                line.lineWidth = 9; line.stroke()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// Das Symbol im Menü und in der Begrüßung.
struct BrandMark: View {
    var size: CGFloat = 34
    var body: some View {
        Image(nsImage: Brand.tile(size: size)).accessibilityHidden(true)
    }
}

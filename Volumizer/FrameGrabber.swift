import Foundation
import AppKit
import ScreenCaptureKit

// MARK: - laya-Experiment: Standbild der Szene (nur für die Debug-Anzeige)
//
// Alle 2 s ein kleines Bild (448 px breit) per ScreenCaptureKit: vom größten Fenster der gewählten
// Ton-Quelle, sonst vom Hauptbildschirm (ohne Couchpegel selbst). Pro Bild nur zwei billige Zahlen:
// mittlere Helligkeit und wie stark es sich vom letzten Bild unterscheidet (16×9-Miniatur).
// Ob laya das Bild überhaupt ansieht, entscheidet der LayaClient (nur bei Änderungen).
//
// DRM: Netflix, Prime & Co. liefern im Film oft nur Schwarz. Das melden wir als "schwarz".

enum FrameState: String {
    case ok, schwarz, fehlt, aus, keineErlaubnis = "keine Erlaubnis"
}

struct GrabbedFrame {
    let state: FrameState
    let image: CGImage?        // nur bei .ok
    let change: Double         // 0…1, mittlere Helligkeitsänderung zur letzten Miniatur
}

final class FrameGrabber: @unchecked Sendable {
    /// Wird nach jedem Bild aufgerufen (auf einem Hintergrund-Task).
    var onFrame: ((GrabbedFrame) -> Void)?

    static let interval: Double = 2

    private let lock = NSLock()
    private var bundleID: String?          // nil = ganzer Bildschirm
    private var task: Task<Void, Never>?
    private var askedThisRun = false       // höchstens einmal pro App-Start nach der Erlaubnis fragen
    /// Nur wenn der Nutzer es angestoßen hat, nach der Erlaubnis fragen (laya ist standardmäßig an –
    /// ohne Klick soll macOS keinen Dialog zeigen).
    var mayAsk = false
    private var lastThumb: [Double] = []

    func setSource(bundleID: String?) {
        lock.withLock { self.bundleID = bundleID }
    }

    func start() {
        guard task == nil else { return }
        // Erlaubnis einmal prüfen. Fehlt sie, genau einmal fragen und dann NICHT aufnehmen:
        // jeder ScreenCaptureKit-Aufruf ohne Erlaubnis würde den System-Dialog erneut zeigen.
        if !CGPreflightScreenCaptureAccess() {
            if mayAsk && !askedThisRun {
                askedThisRun = true
                _ = CGRequestScreenCaptureAccess()
            }
            onFrame?(GrabbedFrame(state: .keineErlaubnis, image: nil, change: 0))
            return
        }
        lastThumb = []
        task = Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                if let self, let frame = await self.grab() { self.onFrame?(frame) }
                try? await Task.sleep(for: .seconds(FrameGrabber.interval))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func grab() async -> GrabbedFrame? {
        let wanted = lock.withLock { bundleID }
        guard CGPreflightScreenCaptureAccess() else { return GrabbedFrame(state: .keineErlaubnis, image: nil, change: 0) }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() })
                    ?? content.displays.first else { return GrabbedFrame(state: .fehlt, image: nil, change: 0) }

            let filter: SCContentFilter
            if let wanted {
                let windows = content.windows.filter {
                    $0.owningApplication?.bundleIdentifier.hasPrefix(wanted) == true
                        && $0.isOnScreen && $0.frame.width > 200 && $0.frame.height > 150
                }
                guard let main = windows.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height })
                else { return GrabbedFrame(state: .fehlt, image: nil, change: 0) }
                filter = SCContentFilter(desktopIndependentWindow: main)    // größtes Fenster = Video
            } else {
                let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
                filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
            }

            let config = SCStreamConfiguration()
            let rect = filter.contentRect
            let aspect = rect.width > 0 ? rect.height / rect.width : 9.0 / 16.0
            config.width = 448
            config.height = max(1, Int(448 * aspect))
            config.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)

            let thumb = Self.thumbnail(image)
            let luma = thumb.reduce(0, +) / Double(max(thumb.count, 1))
            var change = 1.0
            if lastThumb.count == thumb.count {
                change = zip(thumb, lastThumb).reduce(0) { $0 + abs($1.0 - $1.1) } / Double(thumb.count)
            }
            lastThumb = thumb
            if luma < 0.03 { return GrabbedFrame(state: .schwarz, image: nil, change: change) }
            return GrabbedFrame(state: .ok, image: image, change: change)
        } catch {
            let ns = error as NSError            // -3801 = Bildschirmaufnahme nicht erlaubt
            return GrabbedFrame(state: ns.code == -3801 ? .keineErlaubnis : .fehlt, image: nil, change: 0)
        }
    }

    /// Helligkeit 0…1 je Feld einer 16×9-Miniatur.
    static func thumbnail(_ image: CGImage) -> [Double] {
        let w = 16, h = 9
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return stride(from: 0, to: px.count, by: 4).map {
            (0.2126 * Double(px[$0]) + 0.7152 * Double(px[$0 + 1]) + 0.0722 * Double(px[$0 + 2])) / 255
        }
    }

    static func jpeg(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.7])
    }
}

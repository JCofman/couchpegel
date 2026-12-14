import Foundation
import AppKit
import ScreenCaptureKit

// MARK: - laya-Experiment: Standbild der Szene (nur für die Debug-Anzeige)
//
// Alle 3 s ein verkleinertes Bild (640 px breit) per ScreenCaptureKit: von den Fenstern der
// gewählten Ton-Quelle, sonst vom Hauptbildschirm (ohne Volumizer selbst). Der LayaClient nimmt
// beim Senden einfach das letzte Bild mit.
//
// DRM: Netflix, Prime & Co. in Safari/Chrome/TV-App liefern oft nur Schwarz. Das erkennen wir an der
// mittleren Helligkeit und schicken dann kein Bild, sondern melden "schwarz".

enum FrameState: String {
    case ok, schwarz, fehlt, aus, keineErlaubnis = "keine Erlaubnis"
}

final class FrameGrabber: @unchecked Sendable {
    private let lock = NSLock()
    private var jpeg: Data?
    private var state: FrameState = .aus
    private var bundleID: String?          // nil = ganzer Bildschirm
    private var task: Task<Void, Never>?
    private var askedThisRun = false       // höchstens einmal pro App-Start nach der Erlaubnis fragen

    /// Letztes Bild (nur wenn brauchbar) und sein Zustand.
    func latest() -> (Data?, FrameState) {
        lock.lock(); defer { lock.unlock() }
        return (jpeg, state)
    }

    func setSource(bundleID: String?) {
        lock.lock(); self.bundleID = bundleID; lock.unlock()
    }

    func start() {
        guard task == nil else { return }
        // Erlaubnis einmal prüfen. Fehlt sie, genau einmal fragen und dann NICHT aufnehmen:
        // jeder ScreenCaptureKit-Aufruf ohne Erlaubnis würde den System-Dialog erneut zeigen.
        if !CGPreflightScreenCaptureAccess() {
            if !askedThisRun {
                askedThisRun = true
                _ = CGRequestScreenCaptureAccess()
            }
            set(nil, .keineErlaubnis)
            return
        }
        task = Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                await self?.grab()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        set(nil, .aus)
    }

    private func set(_ data: Data?, _ s: FrameState) {
        lock.lock(); jpeg = data; state = s; lock.unlock()
    }

    private func grab() async {
        let wanted = lock.withLock { bundleID }
        guard CGPreflightScreenCaptureAccess() else { set(nil, .keineErlaubnis); return }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() })
                    ?? content.displays.first else { set(nil, .fehlt); return }

            let filter: SCContentFilter
            if let wanted {
                let windows = content.windows.filter {
                    $0.owningApplication?.bundleIdentifier.hasPrefix(wanted) == true
                        && $0.isOnScreen && $0.frame.width > 200 && $0.frame.height > 150
                }
                guard !windows.isEmpty else { set(nil, .fehlt); return }
                // Das größte Fenster der App ist fast immer das Video
                let main = windows.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }!
                filter = SCContentFilter(desktopIndependentWindow: main)
            } else {
                let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
                filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
            }

            let config = SCStreamConfiguration()
            let rect = filter.contentRect
            let aspect = rect.height > 0 ? rect.height / rect.width : 9.0 / 16.0
            config.width = 640
            config.height = max(1, Int(640 * aspect))
            config.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)

            if Self.meanLuma(image) < 0.03 {
                set(nil, .schwarz)
                return
            }
            let rep = NSBitmapImageRep(cgImage: image)
            guard let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.7]) else {
                set(nil, .fehlt); return
            }
            set(data, .ok)
        } catch {
            // -3801 = Bildschirmaufnahme nicht erlaubt
            let ns = error as NSError
            set(nil, ns.code == -3801 ? .keineErlaubnis : .fehlt)
        }
    }

    /// Mittlere Helligkeit 0…1 über ein 32×18-Miniaturbild.
    static func meanLuma(_ image: CGImage) -> Double {
        let w = 32, h = 18
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 1 }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sum = 0.0
        for i in stride(from: 0, to: px.count, by: 4) {
            sum += 0.2126 * Double(px[i]) + 0.7152 * Double(px[i + 1]) + 0.0722 * Double(px[i + 2])
        }
        return sum / Double(w * h) / 255
    }
}

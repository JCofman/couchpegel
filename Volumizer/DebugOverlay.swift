import SwiftUI
import AppKit

// MARK: - Debug-Overlay
//
// Kleines, durchscheinendes Fenster über dem Video: zeigt in Alltagssprache, was Volumizer gerade
// macht und warum. Nimmt keine Klicks und keinen Fokus (der Player bleibt bedienbar), liegt auch über
// Vollbild-Videos und erscheint nicht in Bildschirmaufnahmen (laya sieht es also nicht; FrameGrabber
// nimmt Volumizer-Fenster ohnehin aus).

enum OverlayCorner: String, CaseIterable, Identifiable {
    case topRight = "Oben rechts", topLeft = "Oben links", bottomLeft = "Unten links", bottomRight = "Unten rechts"
    var id: String { rawValue }
}

@MainActor
final class DebugOverlayController {
    private var panel: NSPanel?
    private var host: NSHostingView<DebugOverlayView>?
    private var timer: Timer?
    private let model: AppModel
    private let events = OverlayEvents()
    var corner: OverlayCorner = .topRight { didSet { place() } }

    init(model: AppModel) { self.model = model }

    func show() {
        if panel == nil {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isFloatingPanel = true
            p.level = .statusBar
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            p.ignoresMouseEvents = true
            p.hidesOnDeactivate = false
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.sharingType = .none
            let h = NSHostingView(rootView: DebugOverlayView(model: model, ads: model.ads, events: events))
            p.contentView = h
            panel = p
            host = h
        }
        place()
        panel?.orderFrontRegardless()
        if timer == nil {
            let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    func hide() {
        timer?.invalidate(); timer = nil
        panel?.orderOut(nil)
    }

    private func tick() {
        events.note(DebugOverlayView.headline(model: model, ads: model.ads).text)
        place()
    }

    /// Größe an den Inhalt anpassen und in die gewählte Ecke des Bildschirms legen.
    private func place() {
        guard let panel, let host else { return }
        let size = host.fittingSize
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let vf = screen?.visibleFrame else { return }
        let m: CGFloat = 16
        let x = (corner == .topLeft || corner == .bottomLeft) ? vf.minX + m : vf.maxX - size.width - m
        let y = (corner == .bottomLeft || corner == .bottomRight) ? vf.minY + m : vf.maxY - size.height - m
        let frame = NSRect(x: x, y: y, width: size.width, height: size.height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }
}

/// Die letzten Wechsel der Hauptaktion, mit Uhrzeit.
@MainActor
final class OverlayEvents: ObservableObject {
    @Published private(set) var items: [(Date, String)] = []
    private var last = ""
    func note(_ s: String) {
        guard s != last else { return }
        last = s
        items.insert((Date(), s), at: 0)
        if items.count > 4 { items.removeLast(items.count - 4) }
    }
}

struct DebugOverlayView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var ads: AdDetectionModel
    @ObservedObject var events: OverlayEvents

    struct Headline { let text: String; let icon: String; let color: Color }

    /// Die eine Sache, die gerade am meisten passiert.
    @MainActor
    static func headline(model: AppModel, ads: AdDetectionModel) -> Headline {
        let m = model.meters
        guard model.isRunning else { return Headline(text: "Aus – Originalton", icon: "power", color: .secondary) }
        if !model.processingOn { return Headline(text: "Vergleich – Originalton", icon: "ear", color: .secondary) }
        if m.adMuted > 0.5 { return Headline(text: "Werbung → stumm", icon: "speaker.slash.fill", color: .pink) }
        if m.actionDuckDB > 1 || m.compressionDB > 4 {
            return Headline(text: "Action → leiser", icon: "burst.fill", color: .orange)
        }
        if m.loudDuckDB > 1 { return Headline(text: "Plötzlich laut → leiser", icon: "speaker.badge.exclamationmark", color: .orange) }
        if m.effectiveBoostDB > 0.5 { return Headline(text: "Dialog → lauter", icon: "person.wave.2.fill", color: .accentColor) }
        if m.musicDuckDB > 1 { return Headline(text: "Musik → etwas leiser", icon: "music.note", color: .purple) }
        return Headline(text: "Nichts zu tun", icon: "checkmark.circle", color: .green)
    }

    private var m: DSPMeters { model.meters }

    var body: some View {
        let h = Self.headline(model: model, ads: ads)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: h.icon).foregroundStyle(h.color)
                Text(h.text).font(.system(size: 15, weight: .semibold))
                Spacer(minLength: 0)
            }
            if model.isRunning {
                if m.adMuted > 0.5 {
                    Text("Grund: \(adReason)").font(.caption).foregroundStyle(.secondary)
                }
                section("Was Volumizer macht")
                row("Action", actionText)
                row("Dialog", m.effectiveBoostDB > 0.25 ? String(format: "Stimmen +%.1f dB", m.effectiveBoostDB) : "–")
                row("Musik", m.musicDuckDB > 0.5 ? String(format: "−%.0f dB", m.musicDuckDB) : "–")
                row("Angleichen", abs(m.levelerDB) > 0.5 ? String(format: "%+.0f dB", m.levelerDB) : "–")
                row("Werbung", m.adMuted > 0.5 ? "stumm" : (model.adMute ? "nicht erkannt" : "Stumm-Schalter aus"))

                section("Was erkannt wird")
                if model.sceneDetection {
                    if m.sceneActive > 0.5 {
                        bar("Sprache", m.sceneSpeech, .accentColor)
                        bar("Musik", m.sceneMusic, .purple)
                        bar("Action", m.sceneAction, .orange)
                    } else {
                        row("Ton", "hört zu …")
                    }
                }
                row("Chrome", chromeText)
                if ads.enabled && ads.status.running {
                    row("Werbe-Wert", String(format: "%.0f %% (%@)", ads.status.combined * 100, topAdSignal))
                }
                if model.layaOn { row("Bild (laya)", pictureText) }

                section("Pegel")
                OverlayMeter(title: "Original", db: m.inputDB)
                OverlayMeter(title: "Bearbeitet", db: m.outputDB)
            }
            if !events.items.isEmpty {
                section("Zuletzt")
                ForEach(Array(events.items.enumerated()), id: \.offset) { _, e in
                    Text("\(e.0.formatted(date: .omitted, time: .standard))  \(e.1)")
                        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .frame(width: 300, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .environment(\.colorScheme, .dark)
    }

    // MARK: Texte

    private var actionText: String {
        var parts: [String] = []
        if m.actionDuckDB >= 0.5 { parts.append(String(format: "Szene −%.0f dB", m.actionDuckDB)) }
        if m.compressionDB >= 0.5 { parts.append(String(format: "Spitzen −%.0f dB", m.compressionDB)) }
        return parts.isEmpty ? "–" : parts.joined(separator: ", ")
    }

    private var adReason: String {
        if model.browserAdActive, let t = model.liveBrowserTabs.first(where: \.ad) {
            return "Chrome-Erweiterung meldet Werbung auf \(t.site)"
        }
        return "Ton-Erkennung sicher (\(topAdSignal))"
    }

    private var topAdSignal: String {
        let s = ads.status
        let mx = max(s.repeatScore, s.breakScore * 0.6, s.nowPlayingScore * 0.9)
        if mx < 0.05 { return "kein Signal" }
        if mx == s.repeatScore { return "Spot schon mal gehört" }
        if mx == s.nowPlayingScore * 0.9 { return "Medien-Info" }
        return "Pause + Lautstärkesprung"
    }

    private var chromeText: String {
        guard model.browserAdOn else { return "aus" }
        let live = model.liveBrowserTabs
        if let t = live.first(where: \.ad) { return "Werbung auf \(t.site)" }
        if live.isEmpty { return "nicht verbunden" }
        return live.map(\.site).joined(separator: ", ") + " – keine Werbung"
    }

    private var pictureText: String {
        switch model.layaFrame.state {
        case "keine Erlaubnis": return "keine Bildschirm-Erlaubnis"
        case "schwarz": return "Bild schwarz (Kopierschutz)"
        case "fehlt": return "kein Film-Fenster"
        default: break
        }
        guard let r = model.layaResult else { return "startet …" }
        let age = Int(Date().timeIntervalSince(r.at))
        return r.choice == "werbung"
            ? "Werbung \(Int(r.adProbability * 100)) % (vor \(age) s, nur Anzeige)"
            : "Film (vor \(age) s)"
    }

    // MARK: Bausteine

    private func section(_ t: String) -> some View {
        Text(t.uppercased()).font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary).padding(.top, 2)
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).frame(width: 78, alignment: .leading).foregroundStyle(.secondary)
            Text(value).lineLimit(2)
            Spacer(minLength: 0)
        }
        .font(.caption.monospacedDigit())
    }

    private func bar(_ title: String, _ v: Float, _ color: Color) -> some View {
        HStack {
            Text(title).frame(width: 78, alignment: .leading).foregroundStyle(.secondary)
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(color).frame(width: 140 * CGFloat(min(max(v, 0), 1)))
            }
            .frame(width: 140, height: 5)
            Text("\(Int(v * 100))").frame(width: 28, alignment: .trailing).foregroundStyle(.secondary)
        }
        .font(.caption.monospacedDigit())
    }
}

private struct OverlayMeter: View {
    let title: String
    let db: Float
    var body: some View {
        HStack {
            Text(title).frame(width: 78, alignment: .leading).foregroundStyle(.secondary)
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(db > -3 ? Color.orange : Color.accentColor)
                    .frame(width: 140 * CGFloat(min(max((db + 60) / 60, 0), 1)))
            }
            .frame(width: 140, height: 5)
            Text(db > -99 ? String(format: "%.0f", db) : "–").frame(width: 28, alignment: .trailing).foregroundStyle(.secondary)
        }
        .font(.caption.monospacedDigit())
    }
}

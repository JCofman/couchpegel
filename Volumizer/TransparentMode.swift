import SwiftUI
import AppKit
import os

// MARK: - Transparent-Modus (Debug)
//
// Das Menü bleibt offen (schließt nicht beim Wegklicken) und zeigt statt des A/B-Knopfs immer
// Original (Eingang) und Angepasst (Ausgang) gleichzeitig. Der Ton bleibt dabei bearbeitet.
//
//   Audio-Thread ──MeterFrame pro Block──► MeterRing (trylock, nie blockierend)
//                                              │
//   UI (30 Hz) ◄──── holt alles Neue ab ───────┘ → Verlauf der letzten 15 s

/// Ein Messpaket pro Audio-Block. Nur Floats: wird im Audio-Thread ohne Allokation kopiert.
struct MeterFrame {
    var frames: Float = 0
    var inPeakDB: Float = -100
    var outPeakDB: Float = -100
    var inRMSDB: Float = -100
    var outRMSDB: Float = -100
    var compressionDB: Float = 0     // Kompressor + Limiter (positiv = Absenkung)
    var levelerDB: Float = 0         // Lautstärke-Ausgleich (+/-)
    var adDuckDB: Float = 0          // Werbe-Wächter-Absenkung (positiv)
    var actionDuckDB: Float = 0      // Absenkung durch erkannte Action (positiv)
    var browserDuckDB: Float = 0     // Absenkung durch Browser-Werbesignal (positiv)
    var browserAd: Float = 0         // 1 = Browser meldet Werbung
    var boostDB: Float = 0           // effektive Dialog-Anhebung
    var compRatio: Float = 1
    var compThreshDB: Float = 0
    var loudSegment: Float = 0
    var speech: Float = 0            // geglättet, wie die Regelung sie nutzt
    var music: Float = 0
    var action: Float = 0
    var rawSpeech: Float = 0         // roh vom Klassifizierer
    var rawMusic: Float = 0
    var rawAction: Float = 0
    var sceneActive: Float = 0
    var bypass: Float = 0
}

/// Ringpuffer für MeterFrames. Schreiber (Audio-Thread) nutzt nur trylock und verwirft im
/// seltenen Konfliktfall einen Block, statt zu warten.
final class MeterRing: @unchecked Sendable {
    let capacity: Int
    private let data: UnsafeMutablePointer<MeterFrame>
    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private var writePos = 0
    private var available = 0

    init(capacity: Int) {
        self.capacity = capacity
        data = .allocate(capacity: capacity)
        data.initialize(repeating: MeterFrame(), count: capacity)
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
    }
    deinit {
        data.deallocate()
        lock.deallocate()
    }

    @inline(__always)
    func tryWrite(_ f: MeterFrame) {
        guard os_unfair_lock_trylock(lock) else { return }
        data[writePos] = f
        writePos += 1
        if writePos == capacity { writePos = 0 }
        available = min(available + 1, capacity)
        os_unfair_lock_unlock(lock)
    }

    func read(into dst: UnsafeMutablePointer<MeterFrame>, max: Int) -> Int {
        os_unfair_lock_lock(lock)
        let n = min(available, max)
        var pos = (writePos - available + capacity) % capacity
        for i in 0..<n {
            dst[i] = data[pos]
            pos += 1
            if pos == capacity { pos = 0 }
        }
        available -= n
        os_unfair_lock_unlock(lock)
        return n
    }
}

// MARK: - Modell (UI-Seite)

/// Ein Verlaufspunkt = alles, was in einem UI-Tick (~33 ms) ankam, zusammengefasst.
struct HistoryPoint {
    var f = MeterFrame()
    var empty = true
}

@MainActor
final class TransparentModel: ObservableObject {
    static let tickHz = 30.0
    static let seconds = 15.0
    static var capacity: Int { Int(tickHz * seconds) }

    @Published private(set) var history: [HistoryPoint] = Array(repeating: HistoryPoint(), count: TransparentModel.capacity)
    @Published private(set) var current = MeterFrame()
    /// Spitzenanzeige mit Halten und langsamem Abfall (wie ein Pegelmesser).
    @Published private(set) var inHold: Float = -100
    @Published private(set) var outHold: Float = -100
    @Published private(set) var blocksPerSecond: Double = 0
    @Published private(set) var droppedTicks = 0

    private let ring: MeterRing
    private let scratch = UnsafeMutablePointer<MeterFrame>.allocate(capacity: 4096)
    private var timer: Timer?
    private var blockCounter = 0
    private var lastRateAt = Date()

    init(ring: MeterRing) { self.ring = ring }

    func start() {
        guard timer == nil else { return }
        _ = ring.read(into: scratch, max: 4096)          // Altes verwerfen
        let t = Timer(timeInterval: 1 / Self.tickHz, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        let n = ring.read(into: scratch, max: 4096)
        var p = HistoryPoint()
        if n > 0 {
            var inPow: Float = 0, outPow: Float = 0, total: Float = 0
            var agg = scratch[n - 1]                     // letzter Block: Zustandswerte
            agg.inPeakDB = -100; agg.outPeakDB = -100; agg.compressionDB = 0
            for i in 0..<n {
                let f = scratch[i]
                agg.inPeakDB = max(agg.inPeakDB, f.inPeakDB)
                agg.outPeakDB = max(agg.outPeakDB, f.outPeakDB)
                agg.compressionDB = max(agg.compressionDB, f.compressionDB)
                let w = max(f.frames, 1)
                inPow += powf(10, f.inRMSDB / 10) * w
                outPow += powf(10, f.outRMSDB / 10) * w
                total += w
            }
            agg.inRMSDB = 10 * log10f(max(inPow / total, 1e-12))
            agg.outRMSDB = 10 * log10f(max(outPow / total, 1e-12))
            p.f = agg
            p.empty = false
            current = agg
        } else {
            droppedTicks += 1
        }
        history.removeFirst()
        history.append(p)

        // Spitzen halten, dann ~20 dB/s abfallen
        let decay: Float = 20 / Float(Self.tickHz)
        inHold = max(p.empty ? -100 : p.f.inPeakDB, inHold - decay)
        outHold = max(p.empty ? -100 : p.f.outPeakDB, outHold - decay)

        blockCounter += n
        let now = Date()
        if now.timeIntervalSince(lastRateAt) >= 1 {
            blocksPerSecond = Double(blockCounter) / now.timeIntervalSince(lastRateAt)

            blockCounter = 0
            lastRateAt = now
        }
    }
}

// MARK: - Ansicht im Menü

/// Ersetzt im Transparent-Modus die Pegelanzeige des Menüs: Original und Angepasst nebeneinander.
struct TransparentPanel: View {
    @ObservedObject var app: AppModel
    @ObservedObject var model: TransparentModel

    private let inColor = Color.gray
    private let outColor = Color.accentColor

    var body: some View {
        let c = model.current
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 14) {
                levelColumn(L("Original"), sub: L("Eingang"), color: inColor, peak: c.inPeakDB, rms: c.inRMSDB, hold: model.inHold)
                levelColumn(L("Angepasst"), sub: L("Ausgang · hörst du"), color: outColor, peak: c.outPeakDB, rms: c.outRMSDB, hold: model.outHold)
                delta(c)
            }
            chart(L("Wellenform – grau Original, farbig Angepasst"), height: 64) {
                EnvelopeChart(history: model.history, inColor: inColor, outColor: outColor)
            }
            chart(L("Lautheit RMS (dBFS) – Linie = Ziel %lld dB", Int(app.targetDB)), height: 56) {
                LineChart(history: model.history, lo: -60, hi: 0, guides: [Float(app.targetDB)], series: [
                    .init(color: inColor, width: 1.5) { $0.inRMSDB },
                    .init(color: outColor, width: 2) { $0.outRMSDB },
                ])
            }
            chart(height: 56) {
                LineChart(history: model.history, lo: -24, hi: 12, guides: [0], series: [
                    .init(color: .red, width: 1.5) { -$0.compressionDB },
                    .init(color: .blue, width: 1.5) { $0.levelerDB },
                    .init(color: .orange, width: 1.5) { -$0.adDuckDB },
                    .init(color: .teal, width: 2) { -$0.browserDuckDB },
                    .init(color: .purple, width: 1.5) { -$0.actionDuckDB },
                    .init(color: .green, width: 1.5) { $0.boostDB },
                ])
            } title: {
                legend(L("Regelung (dB)"), [(L("Spitzen"), .red), (L("Ausgleich"), .blue), (L("Werbung"), .orange), ("Browser", .teal), (L("Action"), .purple), (L("Dialog"), .green)])
            }
            chart(height: 44) {
                LineChart(history: model.history, lo: 0, hi: 1, guides: [0.35], shade: { $0.loudSegment > 0.5 }, series: [
                    .init(color: .blue.opacity(0.35), width: 1) { $0.rawSpeech },
                    .init(color: .purple.opacity(0.35), width: 1) { $0.rawMusic },
                    .init(color: .orange.opacity(0.35), width: 1) { $0.rawAction },
                    .init(color: .blue, width: 2) { $0.speech },
                    .init(color: .purple, width: 2) { $0.music },
                    .init(color: .orange, width: 2) { $0.action },
                ])
            } title: {
                legend(L("Szene (dünn = roh)"), [(L("Sprache"), .blue), (L("Musik"), .purple), (L("Action"), .orange)])
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                GridRow {
                    detail(L("Dialog"), String(format: "%+.2f dB", c.boostDB))
                    detail(L("Kompressor"), String(format: L("%.1f:1 ab %.0f"), c.compRatio, c.compThreshDB))
                    detail(L("Spitzen"), String(format: "−%.1f dB", c.compressionDB))
                }
                GridRow {
                    detail(L("Ausgleich"), String(format: "%+.1f dB", c.levelerDB))
                    detail(L("Werbe-Wächter"), c.loudSegment > 0.5 ? String(format: L("AKTIV −%.1f dB"), c.adDuckDB)
                                                                  : String(format: L("ruhig −%.1f dB"), c.adDuckDB))
                    detail(L("Action"), String(format: "−%.1f dB", c.actionDuckDB))
                }
                GridRow {
                    detail(L("Browser-Werbung"), c.browserAd > 0.5 ? String(format: L("AKTIV −%.1f dB"), c.browserDuckDB)
                                                                : String(format: L("ruhig −%.1f dB"), c.browserDuckDB))
                    detail(L("Quelle"), app.browserAdSummary)
                    Text("")
                }
            }
        }
    }

    private func levelColumn(_ title: String, sub: String, color: Color, peak: Float, rms: Float, hold: Float) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(title).font(.callout.bold())
                Text(sub).font(.caption2).foregroundStyle(.secondary)
            }
            BigMeter(peak: peak, rms: rms, hold: hold, color: color).frame(height: 12)
            HStack(spacing: 10) {
                value(L("Spitze"), peak)
                value("RMS", rms)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func delta(_ c: MeterFrame) -> some View {
        let d = (c.inRMSDB > -90 && c.outRMSDB > -90) ? c.outRMSDB - c.inRMSDB : 0
        return VStack(alignment: .trailing, spacing: 2) {
            Text(L("Differenz")).font(.caption2).foregroundStyle(.secondary)
            Text(String(format: "%+.1f dB", d))
                .font(.system(size: 18, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(d < -0.5 ? Color.orange : (d > 0.5 ? Color.green : Color.primary))
            Text("RMS").font(.caption2).foregroundStyle(.tertiary)
        }
        .frame(width: 80, alignment: .trailing)
    }

    private func value(_ label: String, _ db: Float) -> some View {
        HStack(spacing: 3) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(db <= -99 ? "–∞" : String(format: "%.1f", db)).font(.caption).monospacedDigit()
        }
    }

    private func legend(_ title: String, _ items: [(String, Color)]) -> some View {
        HStack(spacing: 8) {
            Text(title).foregroundStyle(.secondary)
            ForEach(items, id: \.0) { item in
                HStack(spacing: 3) {
                    Circle().fill(item.1).frame(width: 6, height: 6)
                    Text(item.0).foregroundStyle(.secondary)
                }
            }
        }
        .font(.caption2)
        .lineLimit(1)
    }

    private func chart<Content: View>(_ title: String, height: CGFloat, @ViewBuilder _ content: () -> Content) -> some View {
        chart(height: height, content) { Text(title).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
    }

    private func chart<Content: View, Title: View>(height: CGFloat, @ViewBuilder _ content: () -> Content,
                                                   @ViewBuilder title: () -> Title) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            title()
            content()
                .frame(height: height)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.05)))
        }
    }

    private func detail(_ label: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(text).font(.caption).monospacedDigit()
        }
    }
}


// MARK: - Zeichnungen

struct BigMeter: View {
    let peak: Float, rms: Float, hold: Float
    let color: Color

    private func x(_ db: Float, _ w: CGFloat) -> CGFloat { w * CGFloat(min(max((db + 60) / 60, 0), 1)) }

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            ctx.fill(Path(roundedRect: CGRect(x: 0, y: 0, width: w, height: h), cornerRadius: 3),
                     with: .color(.primary.opacity(0.08)))
            ctx.fill(Path(CGRect(x: 0, y: 0, width: x(peak, w), height: h)), with: .color(color.opacity(0.4)))
            ctx.fill(Path(CGRect(x: 0, y: h * 0.25, width: x(rms, w), height: h * 0.5)), with: .color(color))
            let hx = x(hold, w)
            ctx.fill(Path(CGRect(x: max(hx - 1, 0), y: 0, width: 2, height: h)),
                     with: .color(hold > -3 ? .red : .primary.opacity(0.7)))
            for db in stride(from: -50, through: -10, by: 10) {            // Skala alle 10 dB
                let gx = x(Float(db), w)
                ctx.fill(Path(CGRect(x: gx, y: h - 4, width: 1, height: 4)), with: .color(.primary.opacity(0.3)))
            }
        }
    }
}

/// Gespiegelte Spitzen-Hüllkurve (lineare Amplitude) – sieht aus wie eine Wellenform.
struct EnvelopeChart: View {
    let history: [HistoryPoint]
    let inColor: Color, outColor: Color

    var body: some View {
        Canvas { ctx, size in
            let n = history.count
            guard n > 1 else { return }
            let dx = size.width / CGFloat(n - 1)
            let mid = size.height / 2
            func amp(_ db: Float) -> CGFloat { CGFloat(min(powf(10, db / 20), 1)) * mid }
            func area(_ pick: (MeterFrame) -> Float) -> Path {
                var p = Path()
                p.move(to: CGPoint(x: 0, y: mid))
                for (i, h) in history.enumerated() {
                    p.addLine(to: CGPoint(x: CGFloat(i) * dx, y: mid - (h.empty ? 0 : amp(pick(h.f)))))
                }
                for (i, h) in history.enumerated().reversed() {
                    p.addLine(to: CGPoint(x: CGFloat(i) * dx, y: mid + (h.empty ? 0 : amp(pick(h.f)))))
                }
                p.closeSubpath()
                return p
            }
            ctx.fill(area { $0.inPeakDB }, with: .color(inColor.opacity(0.45)))
            ctx.fill(area { $0.outPeakDB }, with: .color(outColor.opacity(0.75)))
            ctx.fill(Path(CGRect(x: 0, y: mid, width: size.width, height: 0.5)), with: .color(.primary.opacity(0.3)))
        }
    }
}

struct LineChart: View {
    struct Series {
        let color: Color
        let width: CGFloat
        let pick: (MeterFrame) -> Float
    }
    let history: [HistoryPoint]
    let lo: Float, hi: Float
    var guides: [Float] = []
    var shade: ((MeterFrame) -> Bool)? = nil
    let series: [Series]

    var body: some View {
        Canvas { ctx, size in
            let n = history.count
            guard n > 1 else { return }
            let dx = size.width / CGFloat(n - 1)
            func y(_ v: Float) -> CGFloat {
                size.height * (1 - CGFloat((min(max(v, lo), hi) - lo) / (hi - lo)))
            }
            if let shade {
                for (i, h) in history.enumerated() where !h.empty && shade(h.f) {
                    ctx.fill(Path(CGRect(x: CGFloat(i) * dx, y: 0, width: dx + 0.5, height: size.height)),
                             with: .color(.orange.opacity(0.12)))
                }
            }
            for g in guides {
                ctx.fill(Path(CGRect(x: 0, y: y(g), width: size.width, height: 0.5)), with: .color(.primary.opacity(0.35)))
            }
            for s in series {
                var p = Path()
                var pen = false
                for (i, h) in history.enumerated() {
                    guard !h.empty else { pen = false; continue }
                    let pt = CGPoint(x: CGFloat(i) * dx, y: y(s.pick(h.f)))
                    if pen { p.addLine(to: pt) } else { p.move(to: pt); pen = true }
                }
                ctx.stroke(p, with: .color(s.color), lineWidth: s.width)
            }
            // Achsenbeschriftung
            ctx.draw(Text(String(format: "%g", hi)).font(.system(size: 9)).foregroundColor(.secondary),
                     at: CGPoint(x: 3, y: 2), anchor: .topLeading)
            ctx.draw(Text(String(format: "%g", lo)).font(.system(size: 9)).foregroundColor(.secondary),
                     at: CGPoint(x: 3, y: size.height - 2), anchor: .bottomLeading)
        }
    }
}

import Foundation
import SwiftUI
import os

// MARK: - Werbe-Erkennung: drei Signale → ein Werbe-Wert für den Werbe-Wächter
//
//   Audio-Thread ──(Mono-Original, try-lock)──► SharedState.adRing
//                                                   │ alle 100 ms (Queue "volumizer.ads")
//                        ┌──────────────────────────┼───────────────────────────┐
//                        ▼                          ▼                           ▼
//          1 Wiederholung (Fingerabdruck)   2 Pause/Schnitt + Sprung   4 Medien-Infos (osascript)
//                        └──────────────┬───────────┴───────────────────────────┘
//                                       ▼
//            Werbe-Wert = 1 − (1 − W)·(1 − 0,6·P)·(1 − 0,9·M)      (0 … 1)
//                                       │
//                                       ▼
//        SharedState.params.adScore → Werbe-Wächter im Processor:
//          • Schwelle sinkt (bis −3 dB), Abschnitt wird schneller als Werbung erkannt
//          • ab 0,75 wird sofort abgesenkt ("Laute Abschnitte extra leiser"), auch ohne Lautstärkesprung
//          • ab 0,85 stumm (nur bekannte Spots oder eindeutige Medien-Info erreichen das)
//
// Jedes Signal ist einzeln abschaltbar und im Transparent-Modus sichtbar.
// Fingerabdrücke werden in ~/Library/Application Support/Volumizer/ad-fingerprints.bin gespeichert.

struct AdStatus {
    var running = false
    var combined: Float = 0
    var repeatScore: Float = 0
    var breakScore: Float = 0
    var nowPlayingScore: Float = 0
    var repeatText = ""
    var breakText = ""
    var nowPlayingText = ""
    var clips = 0
    var adClips = 0
    var hashesPerSecond: Float = 0
    var history: [Float] = []           // Werbe-Wert, 2× pro Sekunde, letzte 60 s
}

final class AdDetector: @unchecked Sendable {
    private let shared: SharedState
    private let queue = DispatchQueue(label: "volumizer.ads", qos: .utility)
    private var timer: DispatchSourceTimer?

    // Schalter (nur auf `queue` lesen/schreiben)
    private var repeatOn = true
    private var breakOn = true
    private var nowPlayingOn = true

    private let extractor = FingerprintExtractor()
    private let store = FingerprintStore()
    private lazy var tracker = RepeatTracker(store: store)
    private let breaks = AdBreakDetector()
    private lazy var nowPlaying = NowPlayingWatcher(queue: queue)
    private var npLogic = NowPlayingAdLogic()
    private var npSeen = false

    private let scratch = UnsafeMutablePointer<Float>.allocate(capacity: 192_000)
    private var rate: Double = 0
    private var recent: [FingerprintExtractor.Hash] = []
    private var clipHashes: [FingerprintExtractor.Hash] = []
    private var clipStart = 0
    private var clipEvidence: Float = 0
    private var clipTicks: Float = 0

    private var fp: Float = 0
    private var muteTime: Float = 0             // so lange ist der Werbe-Wert schon „sicher“
    private var suppressed = false              // „Keine Werbung“ oder Zeitlimit: still, bis der Wert abfällt
    private static let maxMuteSeconds: Float = 180
    private var ticks = 0
    private var hashCount = 0
    private var hps: Float = 0
    private var history: [Float] = []
    private var lastSave = Date()
    private var loaded = false

    private let lock = OSAllocatedUnfairLock(initialState: AdStatus())
    var status: AdStatus { lock.withLock { $0 } }

    init(shared: SharedState) {
        self.shared = shared
        nowPlaying.onInfo = { [weak self] info in self?.npInfo(info) }
    }
    deinit { scratch.deallocate() }

    func configure(repeatOn: Bool, breakOn: Bool, nowPlayingOn: Bool) {
        queue.async { [self] in
            self.repeatOn = repeatOn
            self.breakOn = breakOn
            let npChanged = nowPlayingOn != self.nowPlayingOn
            self.nowPlayingOn = nowPlayingOn
            if npChanged && timer != nil { nowPlayingOn ? nowPlaying.start() : nowPlaying.stop() }
            if !repeatOn { fp = 0; tracker.reset() }
            if !breakOn { breaks.reset() }
            if !nowPlayingOn { npLogic.reset(); npSeen = false }
        }
    }

    func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            if !loaded {
                loaded = true
                if let d = try? Data(contentsOf: FingerprintStore.fileURL) { store.load(d) }
            }
            shared.adRing.clear()
            rate = 0
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 0.1, repeating: 0.1)
            t.setEventHandler { [weak self] in self?.pump() }
            t.resume()
            timer = t
            if nowPlayingOn { nowPlaying.start() }
        }
    }

    func stop() {
        queue.async { [self] in
            timer?.cancel()
            timer = nil
            nowPlaying.stop()
            fp = 0; tracker.reset(); breaks.reset(); npLogic.reset(); npSeen = false
            muteTime = 0; suppressed = false
            shared.params.pointee.adScore = 0
            save()
            lock.withLock { $0 = AdStatus(clips: store.clips.count, adClips: store.adClipCount) }
        }
    }

    /// Nutzer sagt „Keine Werbung“: sofort wieder Ton, Abschnitt nie mehr stumm schalten.
    func rejectCurrent() {
        queue.async { [self] in
            tracker.rejectCurrent()
            suppressed = true
            shared.params.pointee.adScore = 0
            save()
        }
    }

    func forgetAll() {
        queue.async { [self] in
            store.clearAll()
            tracker.reset()
            save()
            publish()
        }
    }

    // MARK: Analyse (alle 100 ms)

    private func pump() {
        let sr = Double(shared.meters.pointee.sampleRate)
        if sr > 1000 && sr != rate {
            rate = sr
            extractor.setInputRate(sr)
            breaks.setRate(sr)
        }
        let n = shared.adRing.read(into: scratch, max: 192_000)
        if n > 0 && rate > 0 {
            if repeatOn {
                extractor.feed(scratch, count: n)
                let new = extractor.drain()
                hashCount += new.count
                recent.append(contentsOf: new)
                clipHashes.append(contentsOf: new)
            }
            if breakOn { breaks.feed(scratch, count: n) }
        }
        breaks.tick(dt: 0.1)
        ticks += 1

        // Wiederholung: zweimal pro Sekunde gegen alles Frühere prüfen (RepeatTracker.swift)
        if repeatOn && ticks % 5 == 0 {
            let now = extractor.frameIndex
            let keep = now - Int(8 * FingerprintExtractor.framesPerSecond)
            recent.removeAll { $0.frame < keep }
            fp = tracker.step(recent: recent, frame: now, now: Date().timeIntervalSince1970)
            if ticks % 10 == 0 { hps = Float(hashCount); hashCount = 0 }
        }

        let brk = breakOn ? breaks.score : 0
        let np = nowPlayingOn ? npLogic.score : 0
        var combined = 1 - (1 - fp) * (1 - 0.6 * brk) * (1 - 0.9 * np)
        // Meldet der Browser zuverlässig „hier läuft gerade keine Werbung“, gilt das – kein Raten am Ton.
        if shared.params.pointee.browserNoAd > 0.5 { combined = 0 }
        // Sicherheitsnetz: Der Film darf nie minutenlang stumm bleiben.
        if combined >= 0.85 { muteTime += 0.1 } else if combined < 0.6 { muteTime = 0; suppressed = false }
        if muteTime > Self.maxMuteSeconds { suppressed = true }
        if suppressed { combined = 0 }
        shared.params.pointee.adScore = combined

        // Lernen nur aus sicheren Quellen (Browser-Signal, eindeutige Medien-Info). Lautstärke und
        // Pausen zählen nicht: Die schlagen auch bei lauten Filmstellen an.
        let certain = shared.params.pointee.browserAd > 0.5 || np >= 0.95
        clipEvidence += certain ? 1 : 0
        clipTicks += 1
        finishClipIfNeeded()

        if ticks % 5 == 0 {
            history.append(combined)
            if history.count > 120 { history.removeFirst(history.count - 120) }
            publish()
        }
        if Date().timeIntervalSince(lastSave) > 120 { save() }
    }

    /// Alle ~10 s den abgelaufenen Abschnitt als Fingerabdruck speichern.
    private func finishClipIfNeeded() {
        let clipFrames = 312
        guard extractor.frameIndex - clipStart >= clipFrames + 40 else {
            if !repeatOn { clipHashes.removeAll(keepingCapacity: true); clipStart = extractor.frameIndex }
            return
        }
        let end = clipStart + clipFrames
        let part = clipHashes.filter { $0.frame >= clipStart && $0.frame < end }
        clipHashes.removeAll { $0.frame < end }
        let hint = clipTicks > 0 ? clipEvidence / clipTicks : 0
        let isAd = hint >= 0.8
        store.add(hashes: part, startFrame: clipStart, adHint: hint, isAd: isAd)
        clipStart = end
        clipEvidence = 0; clipTicks = 0
    }

    private func npInfo(_ info: NowPlayingInfo) {
        guard nowPlayingOn, timer != nil else { return }
        npSeen = true
        npLogic.update(info)
    }

    private func save() {
        guard store.dirty else { lastSave = Date(); return }
        let d = store.encode()
        try? d.write(to: FingerprintStore.fileURL, options: .atomic)
        lastSave = Date()
    }

    private func publish() {
        var s = AdStatus()
        s.running = timer != nil
        s.repeatScore = repeatOn ? fp : 0
        s.breakScore = breakOn ? breaks.score : 0
        s.nowPlayingScore = nowPlayingOn ? npLogic.score : 0
        s.combined = shared.params.pointee.adScore
        s.clips = store.clips.count
        s.adClips = store.adClipCount
        s.hashesPerSecond = hps
        s.history = history

        if !repeatOn { s.repeatText = L("aus") }
        else if let m = tracker.lastMatch, Date().timeIntervalSince1970 - tracker.lastMatchTime < 10 {
            let age = m.ageSeconds < 3600 ? "\(Int(m.ageSeconds / 60)) min" : (m.ageSeconds < 86_400 ? "\(Int(m.ageSeconds / 3600)) h" : L("%lld Tg.", Int(m.ageSeconds / 86_400)))
            s.repeatText = L(m.isAd ? "bekannter Spot vor %@ · %lld/%lld Treffer" : "lief schon mal vor %@ · %lld/%lld Treffer", age, m.votes, m.queryHashes)
        } else {
            s.repeatText = hps < 5 ? L("zu leise für Fingerabdruck") : L("nichts Bekanntes · %lld Hashes/s", Int(hps))
        }

        if !breakOn { s.breakText = L("aus") }
        else if let e = breaks.lastEvent {
            let ago = Int(Date().timeIntervalSince(e.at))
            let jump = e.postDB.map { String(format: L("%+.1f dB danach"), $0 - e.preDB) } ?? L("misst …")
            s.breakText = L("%@ vor %lld s · %@", L(e.kind), Int(ago), jump)
        } else {
            s.breakText = L("noch keine Pause erkannt")
        }

        if !nowPlayingOn { s.nowPlayingText = L("aus") }
        else if let err = nowPlaying.lastError { s.nowPlayingText = L("nicht lesbar: %@", String(err.prefix(60))) }
        else if !npSeen { s.nowPlayingText = L("wartet auf macOS …") }
        else if !npLogic.current.available { s.nowPlayingText = L("kein Player meldet etwas") }
        else {
            let c = npLogic.current
            let d = c.duration > 0 ? " · \(Self.time(c.duration))" : ""
            s.nowPlayingText = "\(c.app.isEmpty ? "" : c.app + ": ")„\(c.title)“\(d) – \(npLogic.reason)"
        }
        let snapshot = s
        lock.withLock { $0 = snapshot }
    }

    static func time(_ s: Double) -> String {
        let t = Int(s)
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
}

// MARK: - UI-Modell (Schalter werden gespeichert)

@MainActor
final class AdDetectionModel: ObservableObject {
    private let detector: AdDetector
    private let shared: SharedState
    private let defaults = UserDefaults.standard
    private var timer: Timer?
    private var engineRunning = false

    @Published var enabled: Bool { didSet { save(); apply() } }
    @Published var repeatOn: Bool { didSet { save(); apply() } }
    @Published var breakOn: Bool { didSet { save(); apply() } }
    @Published var nowPlayingOn: Bool { didSet { save(); apply() } }
    @Published private(set) var status = AdStatus()

    init(shared: SharedState) {
        self.shared = shared
        detector = AdDetector(shared: shared)
        defaults.register(defaults: ["adDetect": true, "adRepeat": true, "adBreak": true, "adNowPlaying": true])
        enabled = defaults.bool(forKey: "adDetect")
        repeatOn = defaults.bool(forKey: "adRepeat")
        breakOn = defaults.bool(forKey: "adBreak")
        nowPlayingOn = defaults.bool(forKey: "adNowPlaying")
        apply()
    }

    /// Von AppModel beim Starten/Stoppen der Audio-Engine aufgerufen.
    func engineDidChange(running: Bool) {
        engineRunning = running
        apply()
    }

    func rejectCurrent() { detector.rejectCurrent() }
    func forgetLearned() { detector.forgetAll() }

    private func save() {
        defaults.set(enabled, forKey: "adDetect")
        defaults.set(repeatOn, forKey: "adRepeat")
        defaults.set(breakOn, forKey: "adBreak")
        defaults.set(nowPlayingOn, forKey: "adNowPlaying")
    }

    private func apply() {
        shared.params.pointee.adDetectOn = enabled ? 1 : 0
        detector.configure(repeatOn: repeatOn, breakOn: breakOn, nowPlayingOn: nowPlayingOn)
        if enabled && engineRunning {
            detector.start()
            if timer == nil {
                let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { guard let self else { return }; self.status = self.detector.status }
                }
                RunLoop.main.add(t, forMode: .common)
                timer = t
            }
        } else {
            detector.stop()
            timer?.invalidate()
            timer = nil
            status = AdStatus()
        }
    }
}

// MARK: - Anzeige

/// Kompakte Zeile fürs normale Menü.
struct AdDetectionSummary: View {
    @ObservedObject var ads: AdDetectionModel

    var body: some View {
        if ads.enabled && ads.status.running && ads.status.combined >= 0.5 {
            Label(String(format: L("Werbung vermutet (%.0f %%) – %@"), ads.status.combined * 100, topReason),
                  systemImage: "megaphone")
                .font(.caption).foregroundStyle(.orange).lineLimit(1)
        }
    }

    private var topReason: String {
        let s = ads.status
        let m = max(s.repeatScore, s.breakScore * 0.6, s.nowPlayingScore * 0.9)
        if m == s.repeatScore { return L("Wiederholung") }
        if m == s.nowPlayingScore * 0.9 { return L("Medien-Info") }
        return L("Pause + Sprung")
    }
}

/// Ausführliche Ansicht für den Transparent-Modus: jedes Signal mit Schalter und Wert.
struct AdDetectionPanel: View {
    @ObservedObject var ads: AdDetectionModel
    let running: Bool
    let levelerOn: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(L("Werbe-Erkennung")).font(.caption.bold())
                if ads.enabled && ads.status.running {
                    bar(ads.status.combined, width: 90)
                    Text(String(format: "%.0f %%", ads.status.combined * 100))
                        .font(.caption.bold()).monospacedDigit()
                        .foregroundStyle(ads.status.combined >= 0.75 ? Color.orange : (ads.status.combined >= 0.4 ? Color.yellow : Color.secondary))
                    Text(ads.status.combined >= 0.75 ? L("→ wird abgesenkt") : (ads.status.combined >= 0.3 ? L("→ Wächter empfindlicher") : ""))
                        .font(.caption2).foregroundStyle(.secondary)
                } else {
                    Text(!ads.enabled ? L("aus") : (running ? L("startet …") : L("wartet auf Start")))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if ads.enabled && ads.status.running && !ads.status.history.isEmpty {
                    Sparkline(values: ads.status.history).frame(width: 110, height: 16)
                        .help(L("Werbe-Wert der letzten 60 s"))
                }
            }
            if ads.enabled {
                signal(L("Wiederholung"), "repeat", $ads.repeatOn, ads.status.repeatScore, ads.status.repeatText,
                       help: L("Ton-Fingerabdruck: Lief dieser Abschnitt schon einmal (vor > 4 min oder in einer früheren Sitzung)? Gespeichert: %lld Abschnitte, davon %lld als Werbung gelernt.", ads.status.clips, ads.status.adClips))
                signal(L("Pause"), "pause", $ads.breakOn, ads.status.breakScore, ads.status.breakText,
                       help: L("Kurze Stille oder harter Schnitt, danach lauter als vorher"))
                signal(L("Medien-Info"), "info.circle", $ads.nowPlayingOn, ads.status.nowPlayingScore, ads.status.nowPlayingText,
                       help: L("Titel/Länge aus „Läuft gerade“ von macOS (privates MediaRemote, über osascript gelesen)"))
                HStack {
                    Text(L("%lld Abschnitte gemerkt · %lld als Werbung", ads.status.clips, ads.status.adClips))
                        .font(.caption2).foregroundStyle(.tertiary)
                    if !levelerOn {
                        Text(L("· Lautstärke-Ausgleich ist aus, Werbung wird nicht abgesenkt"))
                            .font(.caption2).foregroundStyle(.orange)
                    }
                    Spacer()
                    Button(L("Vergessen")) { ads.forgetLearned() }
                        .buttonStyle(.borderless).font(.caption2)
                        .help(L("Alle gespeicherten Ton-Fingerabdrücke löschen"))
                }
            }
        }
    }

    private func signal(_ title: String, _ icon: String, _ on: Binding<Bool>, _ value: Float, _ text: String, help: String) -> some View {
        HStack(spacing: 6) {
            Toggle(isOn: on) { Label(title, systemImage: icon) }
                .toggleStyle(.checkbox).controlSize(.small).font(.caption)
                .frame(width: 118, alignment: .leading)
            bar(on.wrappedValue ? value : 0, width: 50)
            Text(on.wrappedValue ? String(format: "%3.0f", value * 100) : " –")
                .font(.caption2).monospacedDigit().foregroundStyle(.secondary).frame(width: 22, alignment: .trailing)
            Text(text).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .help(help)
    }

    private func bar(_ v: Float, width: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            Capsule().fill(.quaternary)
            Capsule().fill(v >= 0.75 ? Color.orange : (v >= 0.4 ? Color.yellow : Color.accentColor))
                .frame(width: width * CGFloat(min(max(v, 0), 1)))
        }
        .frame(width: width, height: 5)
    }
}

private struct Sparkline: View {
    let values: [Float]
    var body: some View {
        Canvas { ctx, size in
            guard values.count > 1 else { return }
            var path = Path()
            let n = 120
            for (i, v) in values.enumerated() {
                let x = size.width * CGFloat(n - values.count + i) / CGFloat(n - 1)
                let y = size.height * (1 - CGFloat(min(max(v, 0), 1)))
                i == 0 ? path.move(to: CGPoint(x: x, y: y)) : path.addLine(to: CGPoint(x: x, y: y))
            }
            ctx.stroke(path, with: .color(.orange), lineWidth: 1.2)
            var mid = Path()
            mid.move(to: CGPoint(x: 0, y: size.height * 0.25))
            mid.addLine(to: CGPoint(x: size.width, y: size.height * 0.25))
            ctx.stroke(mid, with: .color(.secondary.opacity(0.3)), style: StrokeStyle(lineWidth: 0.5, dash: [2, 2]))
        }
    }
}

/// Hauptschalter im Menü.
struct AdMasterToggle: View {
    @ObservedObject var ads: AdDetectionModel
    var body: some View {
        Toggle(L("Werbe-Erkennung (Wiederholung, Pausen, Medien-Info)"), isOn: $ads.enabled)
            .help(L("Erkennt Werbespots beim zweiten Mal am Ton-Fingerabdruck, an Pausen mit Lautstärkesprung und an den Medien-Infos von macOS. Hilft dem Werbe-Wächter; Details im Transparent-Modus."))
    }
}

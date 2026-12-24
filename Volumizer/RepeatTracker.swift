import Foundation

// MARK: - Wiederholungen verfolgen: Wann beginnt, wann endet ein bekannter Spot?
//
// Eine Wiederholung allein ist noch keine Werbung: Auch Serien-Intros, Rückblenden und
// Zurückspulen wiederholen sich. Als Werbung (→ stumm) zählt ein Abschnitt nur, wenn
//   • er früher schon sicher als Werbung gelernt wurde (Browser-Signal, Medien-Info, Werbeblock), oder
//   • direkt davor ein anderer bekannter Abschnitt aus anderer Zeit lief (= Werbeblock), oder
//   • er schon mindestens dreimal wiederholt wurde.
// Läuft derselbe Versatz länger als 75 s am Stück, wurde zurückgespult → nie stumm.
//
// Ende: Ist der Versatz bekannt, reichen die letzten 2,5 s zum Nachprüfen. So kommt der Ton rund
// 3 s nach dem Spot zurück statt erst, wenn das 6-s-Suchfenster leer ist.

final class RepeatTracker {
    private struct Run {
        var session: UInt32
        var offset: Int64           // gespeicherte Zeit − aktuelle Zeit (Spektren)
        var start: Int
        var lastAlive: Int
        var clips: Set<UInt32>
        var isAd = false
        var rejected = false
        var otherSession: Bool
        func continues(_ m: FingerprintMatch) -> Bool { m.session == session && abs(m.offset - offset) <= 3 }
    }

    static let uncertainScore: Float = 0.5
    static let maxSpotSeconds = 75.0
    private static let fps = FingerprintExtractor.framesPerSecond

    private let store: FingerprintStore
    private var run: Run?
    private var last: Run?              // zuletzt beendeter Abschnitt
    private(set) var lastMatch: FingerprintMatch?
    private(set) var lastMatchTime: Double = 0

    init(store: FingerprintStore) { self.store = store }

    func reset() { run = nil; last = nil }

    /// Alle 0,5 s aufrufen. `recent`: Hashes der letzten ≥ 6 s. Ergebnis: 0 = nichts, 0,5 = lief schon mal, 1 = Werbung.
    func step(recent: [FingerprintExtractor.Hash], frame: Int, now: Double) -> Float {
        if var r = run {
            let from = frame - Int(2.5 * Self.fps)
            let q = recent.drop { $0.frame < from }
            if store.alignedVotes(q, session: r.session, offset: r.offset) >= 3 { r.lastAlive = frame }
            // Leise Stellen haben kaum Hashes: dort etwas länger warten
            let patience = q.count < 10 ? 2.5 : 0.9
            if Double(frame - r.lastAlive) / Self.fps > patience {
                last = r; run = nil
            } else { run = r }
        }
        let from = frame - Int(6 * Self.fps)
        let q = recent.drop { $0.frame < from }
        // Läuft schon ein Abschnitt, nur auf einen klar anderen wechseln (nächster Spot im Block)
        if let m = store.match(q, now: now), run == nil || !run!.continues(m) {
            // Nach dem Ende liegen noch alte Treffer im 6-s-Fenster: nur starten, wenn er *jetzt* läuft
            let tail = recent.drop { $0.frame < frame - Int(2.5 * Self.fps) }
            if store.alignedVotes(tail, session: m.session, offset: m.offset) >= 5 { begin(m, frame: frame, now: now) }
        }
        guard var r = run else { return 0 }
        let sourceClip = store.clipID(session: r.session, frame: Int64(frame) + r.offset)
        if let id = sourceClip, !r.clips.contains(id) {
            r.clips.insert(id)
            if store.clips[id]?.isAd == true && !r.rejected { r.isAd = true }
        }
        if r.clips.contains(where: { store.clips[$0]?.never == true }) { r.rejected = true }
        if Double(frame - r.start) / Self.fps > Self.maxSpotSeconds { r.rejected = true }
        if r.isAd && !r.rejected { r.clips.forEach { store.markAd($0, now: now) } }
        run = r
        lastMatchTime = now
        lastMatch?.isAd = r.isAd && !r.rejected
        return r.rejected ? 0 : (r.isAd ? 1 : Self.uncertainScore)
    }

    private func begin(_ m: FingerprintMatch, frame: Int, now: Double) {
        lastMatch = m
        // Aussetzer im selben Abschnitt (z. B. Zurückspulen mit leiser Stelle) → derselbe Lauf geht weiter
        if let l = last, l.continues(m), Double(frame - l.lastAlive) / Self.fps < 30 {
            var l = l
            l.lastAlive = frame
            run = l; last = nil
            return
        }
        let previous = run ?? last
        store.noteRepeat(m.clipID, now: now)
        var r = Run(session: m.session, offset: m.offset, start: frame - Int(3 * Self.fps), lastAlive: frame,
                    clips: [m.clipID], otherSession: m.otherSession)
        r.isAd = store.clips[m.clipID]?.isAd ?? false
        // Werbeblock: unmittelbar davor lief ein anderer bekannter Abschnitt in Spotlänge.
        // Ein kleiner Versatz-Sprung in derselben Sitzung ist dagegen Vor-/Zurückspulen.
        if let p = previous, !p.rejected, Double(frame - p.lastAlive) / Self.fps < 10,
           Double(p.lastAlive - p.start) / Self.fps >= 5,
           p.session != m.session || abs(p.offset - m.offset) > Int64(120 * Self.fps) {
            r.isAd = true
            p.clips.forEach { store.markAd($0, now: now) }
        }
        run = r
        last = nil
    }

    /// „Keine Werbung“: laufenden Abschnitt dauerhaft ausnehmen.
    func rejectCurrent() {
        guard var r = run else { return }
        r.rejected = true
        r.clips.forEach { store.markNever($0) }
        run = r
    }
}

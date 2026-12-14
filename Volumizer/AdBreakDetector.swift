import Foundation

// MARK: - Werbe-Erkennung, Idee 2: Pause / harter Schnitt vor der Werbung
//
// Vor Werbeblöcken (und zwischen einzelnen Spots) gibt es oft eine kurze Stille oder einen harten
// Schnitt im Ton. Allein ist das ein schwaches Signal (Filme haben auch Pausen); zusammen mit
// einem Lautstärkesprung danach ist es ein gutes:
//
//   Stille ≥ 0,25 s (oder harter Schnitt)  ─►  3 s abwarten  ─►  Lautheit danach vs. 8 s davor
//                                                                 │
//                                                Sprung ≥ +2 dB → hoher Wert, sonst niedriger
//   Der Wert klingt über ~40 s ab (typische Spotlänge 15–45 s); weitere Pausen kurz danach
//   (nächster Spot im Block) halten ihn oben.
//
// Bekommt dieselben Mono-Samples wie der Fingerabdruck (Analyse-Queue, kein Audio-Thread).

final class AdBreakDetector {
    struct Event {
        var kind: String          // "Pause" oder "Schnitt"
        var at: Date
        var preDB: Float
        var postDB: Float?
        var score: Float
    }

    private(set) var score: Float = 0
    private(set) var lastEvent: Event?
    private(set) var programDB: Float = -30         // laufende Programmlautheit (~10 s)

    private var frameLen = 960                      // 20 ms (wird an die Abtastrate angepasst)
    private var acc: Float = 0
    private var accN = 0
    private var silentFrames = 0
    private var level100: [Float] = []              // 100-ms-Pegel der letzten 8 s
    private var sub = 0
    private var subAcc: Float = 0
    private var pending: (event: Event, wait: Int, sum: Float, n: Int)?
    private var lastEventTime = Date.distantPast
    private var prev100: Float = -100

    func setRate(_ r: Double) { frameLen = max(Int(r * 0.02), 1); reset() }

    func reset() {
        score = 0; lastEvent = nil; pending = nil; silentFrames = 0; level100.removeAll()
        acc = 0; accN = 0; sub = 0; subAcc = 0; prev100 = -100
    }

    /// Mono-Samples in Eingangs-Abtastrate.
    func feed(_ x: UnsafePointer<Float>, count: Int) {
        for i in 0..<count {
            acc += x[i] * x[i]
            accN += 1
            if accN == frameLen {
                frame(db: 10 * log10f(acc / Float(frameLen) + 1e-12))
                acc = 0; accN = 0
            }
        }
    }

    /// Alle 0,1 s aufrufen (abklingen lassen).
    func tick(dt: Float) {
        score *= expf(-dt / 40)
        if score < 0.02 { score = 0 }
    }

    private func frame(db: Float) {
        let silenceThresh = max(-60, programDB - 30)
        let silent = db < silenceThresh
        if silent {
            silentFrames += 1
        } else {
            if silentFrames >= 12 && silentFrames <= 300 {            // 0,24 … 6 s Stille
                trigger("Pause")
            }
            silentFrames = 0
            programDB += (db - programDB) * (1 - expf(-0.02 / 10))
        }
        // 100-ms-Pegel für Vorher/Nachher und harten Schnitt
        subAcc += powf(10, db / 10)
        sub += 1
        if sub == 5 {
            let l = 10 * log10f(subAcc / 5 + 1e-12)
            sub = 0; subAcc = 0
            level100.append(l)
            if level100.count > 80 { level100.removeFirst() }
            // Harter Schnitt: von deutlich leise auf Programmlautheit in 100 ms
            if prev100 < programDB - 15 && l > programDB - 3 && silentFrames == 0 && pending == nil {
                trigger("Schnitt")
            }
            prev100 = l
            if var p = pending {
                p.sum += powf(10, l / 10); p.n += 1; p.wait -= 1
                if p.wait <= 0 { finish(p.event, postDB: 10 * log10f(p.sum / Float(max(p.n, 1)) + 1e-12)) ; pending = nil }
                else { pending = p }
            }
        }
    }

    private func trigger(_ kind: String) {
        guard pending == nil else { return }
        // Lautheit der 8 s davor (ohne Stille)
        let loud = level100.filter { $0 > -60 }
        guard loud.count >= 20 else { return }
        let pre = 10 * log10f(loud.map { powf(10, $0 / 10) }.reduce(0, +) / Float(loud.count))
        pending = (Event(kind: kind, at: Date(), preDB: pre, postDB: nil, score: 0), 30, 0, 0)
    }

    private func finish(_ e: Event, postDB: Float) {
        var e = e
        e.postDB = postDB
        let jump = postDB - e.preDB
        var s: Float
        if jump >= 2 { s = min(0.45 + 0.1 * (jump - 2), 0.95) }       // lauter danach: typisch Werbung
        else if jump > -1 { s = 0.25 }
        else { s = 0.1 }
        if e.kind == "Schnitt" { s *= 0.7 }                           // Schnitte gibt es im Film oft
        // Weitere Pause bald nach der letzten, während der Wert noch hoch ist → nächster Spot im Block
        if Date().timeIntervalSince(lastEventTime) < 75 && score > 0.35 { s = max(s, min(score + 0.15, 0.9)) }
        e.score = s
        lastEvent = e
        lastEventTime = e.at
        score = max(score, s)
    }
}

import Foundation
import Accelerate

// MARK: - Werbe-Erkennung, Idee 1: Wiederholungen per Ton-Fingerabdruck
//
// Prinzip wie bei Shazam ("Constellation Map"):
//   Mono-Ton ─► auf 8 kHz bringen ─► Spektrum alle 32 ms ─► markante Spitzen (Frequenz/Zeit)
//            ─► je zwei Spitzen ergeben einen Hash (f1, f2−f1, Δt) mit Zeitstempel
// Derselbe Werbespot erzeugt immer wieder dieselben Hashes mit gleichem zeitlichen Abstand –
// unabhängig von Lautstärke und unabhängig davon, ob der Film darüber anders weiterläuft.
// Läuft gerade etwas, das vor mehr als 4 Minuten (oder in einer früheren Sitzung) schon einmal
// lief, ist das sehr wahrscheinlich ein Werbespot (Filme wiederholen sich nicht wortgleich).
// Alles läuft auf der Analyse-Queue der Werbe-Erkennung, nie im Audio-Thread.

/// Rechnet einen Mono-Strom beliebiger Abtastrate in Fingerabdruck-Hashes um.
final class FingerprintExtractor {
    static let rate: Double = 8000
    static let fftSize = 512
    static let hop = 256                       // 32 ms → 31,25 Spektren pro Sekunde
    static let bins = 256
    static let framesPerSecond = rate / Double(hop)

    struct Hash { var value: UInt32; var frame: Int }   // frame = Zeit der ersten Spitze

    private(set) var frameIndex = 0             // Nummer des nächsten Spektrums
    private var inRate: Double = 48_000

    // Tiefpass (2× Biquad 3,4 kHz) + lineare Interpolation auf genau 8 kHz,
    // damit Fingerabdrücke von 44,1-, 48- und 96-kHz-Geräten zueinander passen.
    private var lp1 = MonoBiquad(), lp2 = MonoBiquad()
    private var resPos: Double = 0              // Position des nächsten Ausgangssamples (in Eingangssamples)
    private var prevSample: Float = 0
    private var step: Double = 6

    // Analysefenster
    private var win = [Float](repeating: 0, count: FingerprintExtractor.fftSize)
    private var fill = 0
    private let hann: [Float]
    private let fftSetup: FFTSetup
    private var re = [Float](repeating: 0, count: FingerprintExtractor.fftSize / 2)
    private var im = [Float](repeating: 0, count: FingerprintExtractor.fftSize / 2)
    private var windowed = [Float](repeating: 0, count: FingerprintExtractor.fftSize)
    private var mags = [Float](repeating: 0, count: FingerprintExtractor.fftSize / 2)

    // Spitzensuche mit Verzögerung: ±R Spektren, ±B Frequenzbänder
    private static let R = 6
    private static let B = 12
    private var spec: [[Float]] = Array(repeating: [Float](repeating: -120, count: bins), count: 2 * R + 1)
    private var dilated: [[Float]] = Array(repeating: [Float](repeating: -120, count: bins), count: 2 * R + 1)
    private var specFrame = [Int](repeating: -1, count: 2 * R + 1)

    // Bisher gefundene Spitzen (für Paare), höchstens ~1,2 s zurück
    private var peaks: [(frame: Int, bin: Int)] = []
    /// Neue Hashes seit dem letzten `drain()`.
    private(set) var output: [Hash] = []

    init() {
        hann = (0..<FingerprintExtractor.fftSize).map { 0.5 - 0.5 * cosf(2 * .pi * Float($0) / Float(FingerprintExtractor.fftSize)) }
        fftSetup = vDSP_create_fftsetup(9, FFTRadix(kFFTRadix2))!
        setInputRate(48_000)
    }
    deinit { vDSP_destroy_fftsetup(fftSetup) }

    func setInputRate(_ r: Double) {
        inRate = r
        step = r / FingerprintExtractor.rate
        lp1.setLowpass(f0: 3400, q: 0.54, fs: Float(r))
        lp2.setLowpass(f0: 3400, q: 1.31, fs: Float(r))
        resPos = 0
    }

    func drain() -> [Hash] {
        let o = output
        output.removeAll(keepingCapacity: true)
        return o
    }

    /// Nimmt Mono-Samples in Eingangs-Abtastrate.
    func feed(_ x: UnsafePointer<Float>, count: Int) {
        for i in 0..<count {
            let s = lp2.process(lp1.process(x[i]))
            // Ausgangssamples, die zwischen prevSample (Position -1) und s (Position 0) liegen
            while resPos <= 0 {
                let t = Float(resPos + 1)          // 0…1 zwischen prev und s
                push8k(prevSample + (s - prevSample) * t)
                resPos += step
            }
            resPos -= 1
            prevSample = s
        }
    }

    private func push8k(_ v: Float) {
        win[fill] = v
        fill += 1
        if fill == FingerprintExtractor.fftSize {
            analyzeFrame()
            // Hälfte behalten (Hop = N/2)
            let h = FingerprintExtractor.hop
            for i in 0..<(FingerprintExtractor.fftSize - h) { win[i] = win[i + h] }
            fill = FingerprintExtractor.fftSize - h
        }
    }

    private func analyzeFrame() {
        let n = FingerprintExtractor.fftSize
        vDSP_vmul(win, 1, hann, 1, &windowed, 1, vDSP_Length(n))
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBufferPointer { wp in
                    wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                vDSP_fft_zrip(fftSetup, &split, 1, 9, FFTDirection(FFT_FORWARD))
                ip[0] = 0                          // Nyquist-Anteil (steckt in imag[0]) verwerfen
                vDSP_zvmags(&split, 1, &mags, 1, vDSP_Length(n / 2))
            }
        }
        // in dB, Rauschgrenze
        let slot = frameIndex % spec.count
        var sum: Float = 0
        for f in 0..<FingerprintExtractor.bins {
            let d = 10 * log10f(mags[f] + 1e-10)
            spec[slot][f] = d
            sum += d
        }
        // Frequenz-Maximum über ±B vorberechnen
        let B = FingerprintExtractor.B
        for f in 0..<FingerprintExtractor.bins {
            var m: Float = -200
            let lo = max(0, f - B), hi = min(FingerprintExtractor.bins - 1, f + B)
            for g in lo...hi where spec[slot][g] > m { m = spec[slot][g] }
            dilated[slot][f] = m
        }
        specFrame[slot] = frameIndex
        _ = sum
        frameIndex += 1
        findPeaks()
    }

    /// Spitzen im mittleren Spektrum des Fensters bestimmen (Verzögerung R Spektren).
    private func findPeaks() {
        let R = FingerprintExtractor.R
        let c = frameIndex - 1 - R
        guard c >= 0 else { return }
        let cs = c % spec.count
        guard specFrame[cs] == c else { return }
        let row = spec[cs]
        // Mittel- und Rauschwert des Spektrums
        var mean: Float = 0
        for f in 4..<220 { mean += row[f] }
        mean /= 216
        if mean < -75 { return }                    // praktisch Stille
        var found: [(Float, Int)] = []
        for f in 6..<220 {
            let v = row[f]
            guard v >= dilated[cs][f], v > mean + 12 else { continue }
            var isMax = true
            for k in 0..<spec.count where k != cs {
                if dilated[k][f] > v { isMax = false; break }
            }
            if isMax { found.append((v, f)) }
        }
        found.sort { $0.0 > $1.0 }
        for (_, f) in found.prefix(4) { addPeak(frame: c, bin: f) }
    }

    /// Neue Spitze als Ziel mit bis zu 4 früheren Anker-Spitzen verbinden.
    private func addPeak(frame: Int, bin: Int) {
        var paired = 0
        var i = peaks.count - 1
        while i >= 0 && paired < 4 {
            let a = peaks[i]
            i -= 1
            let dt = frame - a.frame
            if dt < 2 { continue }
            if dt > 32 { break }
            let df = bin - a.bin
            if abs(df) > 60 { continue }
            let h = UInt32(a.bin) << 12 | UInt32(df + 64) << 5 | UInt32(dt - 1)
            output.append(Hash(value: h, frame: a.frame))
            paired += 1
        }
        peaks.append((frame, bin))
        if peaks.count > 400 { peaks.removeFirst(peaks.count - 200) }
    }
}

/// Einfacher Mono-Biquad-Tiefpass (RBJ).
struct MonoBiquad {
    var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0
    var z1: Float = 0, z2: Float = 0
    mutating func setLowpass(f0: Float, q: Float, fs: Float) {
        let w0 = 2 * Float.pi * min(f0, 0.45 * fs) / fs
        let alpha = sinf(w0) / (2 * q)
        let c = cosf(w0)
        let a0 = 1 + alpha
        b0 = (1 - c) / 2 / a0
        b1 = (1 - c) / a0
        b2 = (1 - c) / 2 / a0
        a1 = -2 * c / a0
        a2 = (1 - alpha) / a0
    }
    @inline(__always) mutating func process(_ x: Float) -> Float {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }
}

// MARK: - Gespeicherte Fingerabdrücke (auf der Platte, über Sitzungen hinweg)

/// Ein ~10 s langer Abschnitt, der schon einmal lief.
struct FingerprintClip {
    var id: UInt32
    var session: UInt32
    var startFrame: UInt32          // Zeit innerhalb der Sitzung (Spektren)
    var created: Double             // Date().timeIntervalSince1970
    var lastSeen: Double
    var adHint: Float               // Anteil der Zeit, in der andere Signale "Werbung" meldeten
    var repeats: UInt16             // wie oft dieser Abschnitt später wieder lief
    var isAd: Bool
    var never = false               // vom Nutzer als „keine Werbung“ markiert
    var hashes: [UInt32]            // Hash
    var times: [UInt32]             // absolute Spektrum-Nummer in der Sitzung
}

struct FingerprintMatch {
    var clipID: UInt32
    var session: UInt32
    var offset: Int64               // gespeicherte Zeit − aktuelle Zeit (Spektren)
    var votes: Int
    var queryHashes: Int
    var ageSeconds: Double          // wie lange der frühere Abschnitt her ist
    var otherSession: Bool
    var isAd: Bool
    var adHint: Float
    var repeats: UInt16
}

final class FingerprintStore {
    static let maxClips = 4000                   // ≈ 11 h Ton
    static let maxAdClips = 500
    static let keepPlainSeconds: Double = 21 * 24 * 3600   // auch wer nur am Wochenende schaut, erkennt Spots wieder
    static var minAgeSameSession: Double = 240   // eigene letzte 4 min nie als Wiederholung werten

    private(set) var clips: [UInt32: FingerprintClip] = [:]
    private var index: [UInt32: [UInt64]] = [:]  // Hash → (clipID << 32 | time)
    private var nextID: UInt32 = 1
    let session = UInt32.random(in: 1...UInt32.max)
    private(set) var dirty = false

    var adClipCount: Int { clips.values.lazy.filter(\.isAd).count }

    static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Volumizer", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("ad-fingerprints.bin")
    }

    // MARK: Hinzufügen / Suchen

    @discardableResult
    func add(hashes: [FingerprintExtractor.Hash], startFrame: Int, adHint: Float, isAd: Bool,
             now: Double = Date().timeIntervalSince1970) -> UInt32? {
        guard hashes.count >= 30 else { return nil }       // (fast) Stille lohnt nicht
        let id = nextID
        nextID &+= 1
        let clip = FingerprintClip(id: id, session: session, startFrame: UInt32(startFrame),
                                   created: now, lastSeen: now, adHint: adHint, repeats: 0, isAd: isAd,
                                   hashes: hashes.map(\.value), times: hashes.map { UInt32(truncatingIfNeeded: $0.frame) })
        insert(clip)
        dirty = true
        if clips.count > FingerprintStore.maxClips + 100 { prune() }
        return id
    }

    private func insert(_ c: FingerprintClip) {
        clips[c.id] = c
        for k in 0..<c.hashes.count {
            index[c.hashes[k], default: []].append(UInt64(c.id) << 32 | UInt64(c.times[k]))
        }
        if c.id >= nextID { nextID = c.id &+ 1 }
    }

    private var votes: [UInt64: Int32] = [:]
    private var voteClip: [UInt64: UInt32] = [:]

    /// Sucht die letzten Sekunden in allem, was früher lief.
    func match(_ query: ArraySlice<FingerprintExtractor.Hash>, now: Double) -> FingerprintMatch? {
        guard query.count >= 20 else { return nil }
        votes.removeAll(keepingCapacity: true)
        voteClip.removeAll(keepingCapacity: true)
        for q in query {
            guard let list = index[q.value] else { continue }
            if list.count > 400 { continue }                  // zu häufiger Hash, sagt nichts aus
            for p in list {
                let cid = UInt32(p >> 32)
                guard let c = clips[cid] else { continue }
                if c.session == session && now - c.created < FingerprintStore.minAgeSameSession { continue }
                let t = Int64(UInt32(truncatingIfNeeded: p))
                let offset = t - Int64(q.frame)
                let key = UInt64(c.session) << 32 | UInt64(UInt32(truncatingIfNeeded: offset))
                votes[key, default: 0] += 1
                voteClip[key] = cid
            }
        }
        // Beste Ausrichtung (±1 Spektrum Toleranz)
        var bestKey: UInt64 = 0, best: Int32 = 0
        for (k, v) in votes where v >= 3 {
            let lo = k & 0xFFFF_FFFF_0000_0000
            let off = UInt32(truncatingIfNeeded: k)
            let s = v + (votes[lo | UInt64(off &- 1)] ?? 0) + (votes[lo | UInt64(off &+ 1)] ?? 0)
            if s > best { best = s; bestKey = k }
        }
        let minVotes = max(12, Int(Double(query.count) * 0.06))
        guard best >= minVotes, let cid = voteClip[bestKey], let c = clips[cid] else { return nil }
        let offset = Int64(Int32(bitPattern: UInt32(truncatingIfNeeded: bestKey)))
        return FingerprintMatch(clipID: cid, session: c.session, offset: offset, votes: Int(best), queryHashes: query.count,
                                ageSeconds: now - c.created, otherSession: c.session != session,
                                isAd: c.isAd, adHint: c.adHint, repeats: c.repeats)
    }

    /// Treffer bei einem bekannten Versatz (±1 Spektrum). Zufallstreffer liegen dort praktisch bei 0.
    func alignedVotes(_ query: ArraySlice<FingerprintExtractor.Hash>, session: UInt32, offset: Int64) -> Int {
        var n = 0
        for q in query {
            guard let list = index[q.value] else { continue }
            for p in list where abs(Int64(UInt32(truncatingIfNeeded: p)) - Int64(q.frame) - offset) <= 1 {
                if clips[UInt32(p >> 32)]?.session == session { n += 1; break }
            }
        }
        return n
    }

    /// Welcher gespeicherte Abschnitt deckt diese Zeit ab?
    func clipID(session: UInt32, frame: Int64) -> UInt32? {
        clips.values.first { $0.session == session && frame >= Int64($0.startFrame) && frame < Int64($0.startFrame) + 312 }?.id
    }

    /// Ein früher gespeicherter Abschnitt lief erneut (einmal pro Wiederholung aufrufen).
    func noteRepeat(_ id: UInt32, now: Double) {
        guard var c = clips[id] else { return }
        c.repeats &+= 1
        c.lastSeen = now
        if c.repeats >= 3 && !c.never { c.isAd = true }
        clips[id] = c
        dirty = true
    }

    func markAd(_ id: UInt32, now: Double) {
        guard var c = clips[id], !c.never else { return }
        c.isAd = true
        c.lastSeen = now
        clips[id] = c
        dirty = true
    }

    func markNever(_ id: UInt32) {
        guard clips[id] != nil else { return }
        clips[id]!.never = true
        clips[id]!.isAd = false
        dirty = true
    }

    func clearAll() {
        clips.removeAll()
        index.removeAll()
        dirty = true
    }

    /// Alte normale Abschnitte und zu viele Werbe-Abschnitte entfernen, Index neu aufbauen.
    func prune() {
        let now = Date().timeIntervalSince1970
        var plain = clips.values.filter { !$0.isAd && !$0.never && now - $0.created < FingerprintStore.keepPlainSeconds }
        var ads = clips.values.filter { $0.isAd || $0.never }
        plain.sort { $0.created > $1.created }
        ads.sort { $0.lastSeen > $1.lastSeen }
        let keepAds = Array(ads.prefix(FingerprintStore.maxAdClips))
        let keepPlain = Array(plain.prefix(max(FingerprintStore.maxClips - keepAds.count, 0)))
        clips.removeAll(keepingCapacity: true)
        index.removeAll(keepingCapacity: true)
        for c in keepAds + keepPlain { insert(c) }
        dirty = true
    }

    // MARK: Speichern / Laden (einfaches Binärformat)

    private static let magic: UInt32 = 0x564F_4C46  // "VOLF"

    func encode() -> Data {
        var d = Data()
        func put<T>(_ v: T) { withUnsafeBytes(of: v) { d.append(contentsOf: $0) } }
        put(FingerprintStore.magic); put(UInt32(2)); put(UInt32(clips.count))
        for c in clips.values {
            put(c.id); put(c.session); put(c.startFrame); put(c.created); put(c.lastSeen)
            put(c.adHint); put(c.repeats); put(UInt8(c.never ? 2 : (c.isAd ? 1 : 0))); put(UInt32(c.hashes.count))
            c.hashes.withUnsafeBytes { d.append(contentsOf: $0) }
            c.times.withUnsafeBytes { d.append(contentsOf: $0) }
        }
        dirty = false
        return d
    }

    func load(_ d: Data) {
        var pos = 0
        func get<T>(_: T.Type) -> T? {
            let n = MemoryLayout<T>.size
            guard pos + n <= d.count else { return nil }
            let v = d.subdata(in: pos..<(pos + n)).withUnsafeBytes { $0.loadUnaligned(as: T.self) }
            pos += n
            return v
        }
        func getArray(_ count: Int) -> [UInt32]? {
            let n = count * 4
            guard pos + n <= d.count else { return nil }
            let a = d.subdata(in: pos..<(pos + n)).withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
            pos += n
            return a
        }
        guard get(UInt32.self) == FingerprintStore.magic, let version = get(UInt32.self), version == 1 || version == 2,
              let count = get(UInt32.self) else { return }
        for _ in 0..<count {
            guard let id = get(UInt32.self), let s = get(UInt32.self), let sf = get(UInt32.self),
                  let cr = get(Double.self), let ls = get(Double.self), let ah = get(Float.self),
                  let rp = get(UInt16.self), let ad = get(UInt8.self), let n = get(UInt32.self),
                  let hs = getArray(Int(n)), let ts = getArray(Int(n)) else { break }
            // Version 1 hat laute Filmstellen fälschlich als Werbung gelernt → Urteile verwerfen, Ton behalten
            let old = version == 1
            insert(FingerprintClip(id: id, session: s, startFrame: sf, created: cr, lastSeen: ls,
                                   adHint: old ? 0 : ah, repeats: old ? 0 : rp, isAd: !old && ad == 1,
                                   never: !old && ad == 2, hashes: hs, times: ts))
        }
        prune()
        dirty = false
    }
}

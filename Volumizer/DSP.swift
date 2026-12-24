import Foundation
import CoreAudio

// MARK: - Gemeinsamer Zustand zwischen UI und Audio-Thread
//
// Die UI schreibt Parameter, der Audio-Thread liest sie (und umgekehrt für die Pegelanzeige).
// Es sind nur einzelne, ausgerichtete Float-Werte: Lesen/Schreiben ist auf Apple-CPUs atomar,
// daher reicht für diesen Prototyp ein fester Speicherbereich ohne Locks (Locks im Audio-Thread
// würden Aussetzer verursachen).

struct DSPParams {
    var processingOn: Float = 1      // 0 = Original durchreichen (A/B-Vergleich)
    var dialogBoostDB: Float = 4     // 0…10 dB Anhebung im Sprachbereich
    var nightMode: Float = 0.6       // 0…1 Stärke des Kompressors (Ballerszenen)
    var levelerOn: Float = 1         // Lautstärke-Ausgleich (Werbung, laute Abschnitte)
    var adDuckDB: Float = 6          // zusätzliche Absenkung bei erkannten lauten Abschnitten
    var targetDB: Float = -20        // Ziel-Lautheit des Ausgleichs (dBFS RMS)
    var outputGainDB: Float = 0      // Ausgangspegel
    var sceneOn: Float = 1           // Szenen-Erkennung (SoundAnalysis) passt die Regelung an
    var adDetectOn: Float = 1        // Werbe-Erkennung (AdDetector.swift) bekommt Mono-Samples
    var adScore: Float = 0           // 0…1 Werbe-Wert aus Wiederholung/Pause/Medien-Info (vom AdDetector)
    var browserAd: Float = 0         // 1 = Browser-Erweiterung meldet gerade Werbung
    var browserNoAd: Float = 0       // 1 = Browser meldet verlässlich: es läuft ein Video ohne Werbung
    var browserAdDuckDB: Float = 15  // Absenkung während Browser-Werbung (nur wenn adMuteOn aus ist)
    var adMuteOn: Float = 1          // 1 = Werbung stumm schalten (Browser-Signal oder sichere Erkennung)
}

struct DSPMeters {
    var inputDB: Float = -100
    var outputDB: Float = -100
    var compressionDB: Float = 0     // aktuelle Absenkung durch Kompressor + Limiter (positiv)
    var levelerDB: Float = 0         // aktuelle Korrektur durch den Ausgleich (+/-)
    var loudSegment: Float = 0       // 1 = lauter Abschnitt (z. B. Werbung) erkannt
    var sceneSpeech: Float = 0       // geglättete Szenen-Werte, wie sie die Regelung nutzt (0…1)
    var sceneMusic: Float = 0
    var sceneAction: Float = 0
    var sceneActive: Float = 0       // 1 = Klassifizierer liefert Ergebnisse
    var effectiveBoostDB: Float = 0  // tatsächliche Dialog-Anhebung inkl. Szenen-Anteil
    var sampleRate: Float = 48_000   // aktuelle Abtastrate (für die Werbe-Erkennung)
    var adMuted: Float = 0           // 1 = Werbung erkannt, Ton ist gerade stumm
    var actionDuckDB: Float = 0      // Absenkung der ganzen Szene bei erkannter Action (positiv)
    var musicDuckDB: Float = 0       // Absenkung reiner Musik (positiv)
    var loudDuckDB: Float = 0        // Absenkung plötzlich lauter Abschnitte (Werbe-Wächter, positiv)
}

final class SharedState: @unchecked Sendable {
    let params = UnsafeMutablePointer<DSPParams>.allocate(capacity: 1)
    let meters = UnsafeMutablePointer<DSPMeters>.allocate(capacity: 1)
    let scene = UnsafeMutablePointer<SceneInfo>.allocate(capacity: 1)
    /// Mono-Samples für die Szenen-Erkennung (2 s bei 96 kHz).
    let sceneRing = SampleRing(capacity: 192_000)
    /// Mono-Samples (Original) für die Werbe-Erkennung (AdDetector).
    let adRing = SampleRing(capacity: 192_000)
    /// Transparent-Modus: ein Messwert-Paket pro Audio-Block (Audio-Thread → UI, nie blockierend).
    let meterRing = MeterRing(capacity: 4096)
    init() {
        params.initialize(to: DSPParams())
        meters.initialize(to: DSPMeters())
        scene.initialize(to: SceneInfo())
    }
    deinit {
        params.deallocate()
        meters.deallocate()
        scene.deallocate()
    }
}

// MARK: - Bausteine

@inline(__always) private func dbToLin(_ db: Float) -> Float { powf(10, db / 20) }
@inline(__always) private func linToDB(_ lin: Float) -> Float { 20 * log10f(max(lin, 1e-9)) }
@inline(__always) private func powToDB(_ p: Float) -> Float { 10 * log10f(max(p, 1e-12)) }
/// Glättungskoeffizient für eine Zeitkonstante in Sekunden.
@inline(__always) private func coeff(_ seconds: Float, _ fs: Float) -> Float { expf(-1 / (seconds * fs)) }

/// Biquad-Filter (RBJ Audio EQ Cookbook), Stereo, Transposed Direct Form II.
struct Biquad {
    var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0
    var zL1: Float = 0, zL2: Float = 0, zR1: Float = 0, zR2: Float = 0

    mutating func setPeaking(f0: Float, q: Float, gainDB: Float, fs: Float) {
        let a = powf(10, gainDB / 40)
        let w0 = 2 * Float.pi * f0 / fs
        let alpha = sinf(w0) / (2 * q)
        let c = cosf(w0)
        let a0 = 1 + alpha / a
        b0 = (1 + alpha * a) / a0
        b1 = (-2 * c) / a0
        b2 = (1 - alpha * a) / a0
        a1 = (-2 * c) / a0
        a2 = (1 - alpha / a) / a0
    }

    mutating func setLowShelf(f0: Float, gainDB: Float, fs: Float) {
        let a = powf(10, gainDB / 40)
        let w0 = 2 * Float.pi * f0 / fs
        let c = cosf(w0)
        let alpha = sinf(w0) / 2 * sqrtf(2)          // Shelf-Steilheit S = 1
        let sa = 2 * sqrtf(a) * alpha
        let a0 = (a + 1) + (a - 1) * c + sa
        b0 = (a * ((a + 1) - (a - 1) * c + sa)) / a0
        b1 = (2 * a * ((a - 1) - (a + 1) * c)) / a0
        b2 = (a * ((a + 1) - (a - 1) * c - sa)) / a0
        a1 = (-2 * ((a - 1) + (a + 1) * c)) / a0
        a2 = ((a + 1) + (a - 1) * c - sa) / a0
    }

    @inline(__always) mutating func process(_ l: inout Float, _ r: inout Float) {
        let yl = b0 * l + zL1
        zL1 = b1 * l - a1 * yl + zL2
        zL2 = b2 * l - a2 * yl
        let yr = b0 * r + zR1
        zR1 = b1 * r - a1 * yr + zR2
        zR2 = b2 * r - a2 * yr
        l = yl; r = yr
    }
}

// MARK: - Verarbeitungskette
//
//  Eingang ─► Dialog-EQ ─► Ausgleich (langsam, gegen laute Werbung) ─► Kompressor (schnell,
//  gegen Ballerszenen) ─► Make-up ─► Limiter ─► Ausgang
//
//  • Dialog-EQ: Anhebung um 2,2 kHz (Sprachverständlichkeit), leichte Absenkung der tiefen
//    Bässe (Explosionen, Wummern).
//  • Ausgleich: misst die Lautheit über ~2 s und regelt langsam auf eine Ziel-Lautheit.
//    Zusätzlich vergleicht ein "Werbe-Wächter" die aktuelle Lautheit mit dem Durchschnitt der
//    letzten Minute. Ist es mehr als 2 s lang deutlich lauter, wird extra abgesenkt.
//  • Kompressor: reagiert in Millisekunden und drückt kurze, laute Spitzen (Schüsse, Explosionen).
//  • Limiter: fängt alles über -3 dBFS ab, damit nichts verzerrt.
//  • Vorausschau: Der Ton läuft 5 ms verzögert, gemessen wird unverzögert. Kompressor und Limiter
//    sind so schon zu, wenn der Knall kommt.
//
//  Mit Szenen-Erkennung ist die Dialog-Lautheit der Anker: Der langsame Ausgleich lernt nur aus
//  Sprache (nicht aus Explosionen, Musik oder stummer Werbung). Alles, was lauter ist als der Dialog,
//  nimmt eine zweite, schnelle Stufe (excessDB) weg und gibt es sofort wieder frei. Dialoge direkt
//  nach einer Action-Szene sind dadurch nicht mehr zu leise.

final class Processor: @unchecked Sendable {
    private let shared: SharedState
    private var fs: Float = 48_000

    // EQ
    private var presence = Biquad()
    private var lowShelf = Biquad()
    private var lastBoost: Float = .nan

    // Ausgleich / Werbe-Wächter (gemessen in 100-ms-Blöcken)
    private var blockLen = 4800
    private var blockAcc: Float = 0
    private var blockCount = 0
    private var shortDB: Float = -30             // Lautheit der letzten ~2 s
    private var hasMeasurement = false
    private var longDB: Float = -20              // Referenz der letzten ~60 s
    private var desiredGainDB: Float = 0
    private var levelerGainDB: Float = 0
    private var loudTimer: Float = 0             // Sekunden, die es schon "zu laut" ist
    private var inLoudSegment = false
    private var duckDB: Float = 0
    private var browserDuckDB: Float = 0         // Absenkung durch Browser-Werbesignal
    private var muteGain: Float = 1              // 0 = Werbung stumm (linear überblendet)
    private var detectorMute = false             // Werbe-Erkennung sicher (mit Hysterese)
    private var warmup: Float = 5                // Sekunden zum Einmessen der Referenz
    private var dialogDB: Float = -20            // gelernte Dialog-Lautheit
    private var dialogSeconds: Float = 0         // wie viel Sprache schon gemessen wurde
    private var fastDB: Float = -60              // Lautheit der letzten ~0,3 s
    private var excessTargetDB: Float = 0
    private var excessDB: Float = 0              // schnelle Absenkung von allem über Dialog-Lautheit
    private var speechNow: Float = 0
    private var sceneValid = false
    private var adSilenced = false

    // Vorausschau (5 ms)
    private static let delayCapacity = 2048
    private let delayL = Processor.zeroed(delayCapacity)
    private let delayR = Processor.zeroed(delayCapacity)
    private var delayLen = 240
    private var delayPos = 0
    private var limHeld: Float = 1
    private var limHoldCount = 0

    private static func zeroed(_ n: Int) -> UnsafeMutablePointer<Float> {
        let p = UnsafeMutablePointer<Float>.allocate(capacity: n)
        p.initialize(repeating: 0, count: n)
        return p
    }
    deinit { delayL.deallocate(); delayR.deallocate(); monoScratch.deallocate() }

    // Szenen-Erkennung (geglättet, pro Audio-Block aktualisiert)
    private var scSpeech: Float = 0
    private var scMusic: Float = 0
    private var scAction: Float = 0
    private let monoScratch: UnsafeMutablePointer<Float> = {
        let p = UnsafeMutablePointer<Float>.allocate(capacity: 8192)
        p.initialize(repeating: 0, count: 8192)
        return p
    }()

    // Kompressor & Limiter
    private var env: Float = 0
    private var limGain: Float = 1

    // Koeffizienten (pro Block bzw. pro Sample)
    private let blockSeconds: Float = 0.1
    private var bRise: Float = 0, bFall: Float = 0, bLongNormal: Float = 0, bLongLoud: Float = 0
    private var cLevDown: Float = 0, cLevUp: Float = 0, cLevFastUp: Float = 0
    private var cDuck: Float = 0, cDuckRelease: Float = 0
    private var cBrowserDown: Float = 0, cBrowserUp: Float = 0
    private var bDialog: Float = 0, bDialogFirst: Float = 0, bFast: Float = 0
    private var cExcessDown: Float = 0, cExcessUp: Float = 0
    private var cMuteDown: Float = 0, cMuteUp: Float = 0
    private var cAtt: Float = 0, cRel: Float = 0, cLimAtt: Float = 0, cLimRel: Float = 0

    init(shared: SharedState) {
        self.shared = shared
        setSampleRate(48_000)
    }

    func setSampleRate(_ rate: Double) {
        fs = Float(rate)
        blockLen = max(Int(fs * blockSeconds), 1)
        let blockRate = 1 / blockSeconds
        bRise = coeff(2.0, blockRate)   // lauter werden: über ~2 s messen (kurze Knaller zählen kaum)
        bFall = coeff(0.7, blockRate)   // leiser werden: schnell erkennen
        bLongNormal = coeff(60, blockRate)
        bLongLoud = coeff(300, blockRate)
        cLevDown = coeff(1.0, fs)       // zu laut: in ~1 s leiser regeln
        cLevUp = coeff(4.0, fs)         // zu leise: in ~4 s lauter (kein Pumpen in Sprechpausen)
        cLevFastUp = coeff(1.5, fs)     // nach Werbung/Action: schneller zurück
        cDuck = coeff(1.0, fs)
        cDuckRelease = coeff(1.5, fs)
        cBrowserDown = coeff(0.15, fs)  // Browser-Signal ist exakt: schnell leiser
        cBrowserUp = coeff(0.5, fs)     // und nach der Werbung zügig zurück
        cMuteDown = coeff(0.08, fs)     // Werbung: in ~0,2 s stumm (kein Knacksen)
        cMuteUp = coeff(0.25, fs)       // danach in ~0,7 s wieder da
        cAtt = coeff(0.001, fs)         // Kompressor-Attack 1 ms (Schüsse sind sehr kurz)
        cRel = coeff(0.250, fs)         // Kompressor-Release 250 ms
        cLimAtt = coeff(0.001, fs)
        bDialog = coeff(4, blockRate)
        bDialogFirst = coeff(0.7, blockRate)
        bFast = coeff(0.3, blockRate)
        cExcessDown = coeff(0.15, fs)
        cExcessUp = coeff(0.6, fs)
        delayLen = min(max(Int(fs * 0.005), 1), Processor.delayCapacity)
        cLimRel = coeff(0.100, fs)
        lastBoost = .nan
        reset()
    }

    func reset() {
        presence.zL1 = 0; presence.zL2 = 0; presence.zR1 = 0; presence.zR2 = 0
        lowShelf.zL1 = 0; lowShelf.zL2 = 0; lowShelf.zR1 = 0; lowShelf.zR2 = 0
        env = 0; limGain = 1; duckDB = 0; browserDuckDB = 0; muteGain = 1; detectorMute = false; loudTimer = 0; inLoudSegment = false; warmup = 5
        blockAcc = 0; blockCount = 0; hasMeasurement = false
        dialogSeconds = 0; fastDB = -60; excessTargetDB = 0; excessDB = 0
        for i in 0..<Processor.delayCapacity { delayL[i] = 0; delayR[i] = 0 }
        delayPos = 0; limHeld = 1; limHoldCount = 0
    }

    /// Wird alle 100 ms aufgerufen: Lautheit messen, Ziel-Verstärkung setzen, Werbe-Wächter.
    private func updateLoudness(blockDB: Float, _ p: DSPParams) {
        // Stumme Werbung darf die gelernte Film-Lautheit nicht verstellen, sonst ist der Film danach zu leise.
        if adSilenced { excessTargetDB = 0; return }
        fastDB = bFast * fastDB + (1 - bFast) * max(blockDB, -60)
        guard blockDB > -50 else { excessTargetDB = 0; return }   // Stille/Pausen ignorieren
        if !hasMeasurement { shortDB = blockDB; hasMeasurement = true }
        let c = blockDB > shortDB ? bRise : bFall
        shortDB = c * shortDB + (1 - c) * blockDB
        // Dialog-Lautheit lernen: nur klare Sprache ohne Action, Sprechpausen zählen nicht
        if sceneValid && speechNow > 0.5 && scAction < 0.35 && (dialogSeconds < 1 || blockDB > dialogDB - 12) {
            let cd = dialogSeconds < 2 ? bDialogFirst : bDialog
            dialogDB = dialogSeconds == 0 ? blockDB : cd * dialogDB + (1 - cd) * blockDB
            dialogSeconds += blockSeconds
        }
        let reference = sceneValid && dialogSeconds >= 1 ? dialogDB : shortDB
        desiredGainDB = min(max(p.targetDB - reference, -24), 6)   // leise Stellen nur moderat anheben (+6 dB max)
        // Lauter als der Dialog? Schnell wegnehmen. Bei Sprache 3 dB Spielraum für lautes Reden.
        if sceneValid && dialogSeconds >= 1 {
            let room: Float = speechNow > 0.5 ? 3 : 0
            excessTargetDB = max(fastDB + levelerGainDB - (p.targetDB + room), 0) * min(2 * p.nightMode, 1)
        } else { excessTargetDB = 0 }

        if warmup > 0 {                                     // Referenz erst einmessen
            longDB = shortDB
            warmup -= blockSeconds
            return
        }
        let cl = inLoudSegment ? bLongLoud : bLongNormal
        longDB = cl * longDB + (1 - cl) * shortDB
        let diff = shortDB - longDB
        // Szenen-Erkennung hilft dem Werbe-Wächter: laute, musiklastige Abschnitte (typisch Werbung,
        // Trailer, Jingles) werden schneller erkannt; Action-Szenen (Schüsse/Explosionen) gehören
        // zum Film und lösen den Wächter kaum aus – die fängt der Kompressor ab.
        // Werbe-Erkennung (Wiederholung/Pause/Medien-Info, AdDetector.swift): macht den Wächter
        // empfindlicher; ab 0,75 wird auch ohne Lautstärkesprung abgesenkt.
        let ad = min(max(p.adScore, 0), 1)
        let threshold: Float = 4 - 1.5 * scMusic - 3 * ad
        if diff > threshold || ad >= 0.75 {
            let rate = (1 + scMusic + 2 * ad) * (1 - 0.7 * scAction * (1 - ad))
            loudTimer = min(loudTimer + blockSeconds * rate, 3)
        } else if diff < 2 {
            loudTimer = max(loudTimer - 4 * blockSeconds, 0)
        } else {
            loudTimer = max(loudTimer - blockSeconds, 0)
        }
        if !inLoudSegment && loudTimer > 2 { inLoudSegment = true }
        if inLoudSegment && loudTimer <= 0 { inLoudSegment = false }
    }

    /// Verarbeitet einen Stereo-Frame. Wird pro Sample aus dem Audio-Thread aufgerufen.
    @inline(__always)
    private func processFrame(_ l: inout Float, _ r: inout Float, _ p: DSPParams,
                              compRatio: Float, compThresh: Float, makeup: Float, outGain: Float,
                              muteTarget: Float, grMax: inout Float) {
        // 1) Dialog-EQ
        if p.dialogBoostDB > 0.05 {
            lowShelf.process(&l, &r)
            presence.process(&l, &r)
        }

        // 2) Ausgleich + Werbe-Wächter
        if p.levelerOn > 0.5 {
            blockAcc += 0.5 * (l * l + r * r)
            blockCount += 1
            if blockCount >= blockLen {
                updateLoudness(blockDB: powToDB(blockAcc / Float(blockCount)), p)
                blockAcc = 0
                blockCount = 0
            }
            let gap = desiredGainDB - levelerGainDB
            let c = gap < 0 ? cLevDown : (gap > 6 ? cLevFastUp : cLevUp)
            levelerGainDB = c * levelerGainDB + (1 - c) * desiredGainDB

            let ce = excessTargetDB > excessDB ? cExcessDown : cExcessUp
            excessDB = ce * excessDB + (1 - ce) * excessTargetDB

            let duckTarget = inLoudSegment ? p.adDuckDB : 0
            let cd = duckTarget > duckDB ? cDuck : cDuckRelease
            duckDB = cd * duckDB + (1 - cd) * duckTarget
        } else {
            levelerGainDB *= cLevUp
            duckDB *= cDuckRelease
            excessDB *= cExcessUp
            desiredGainDB = 0
            inLoudSegment = false
            loudTimer = 0
        }
        let bTarget = p.browserAd > 0.5 ? p.browserAdDuckDB : 0
        let cb = bTarget > browserDuckDB ? cBrowserDown : cBrowserUp
        browserDuckDB = cb * browserDuckDB + (1 - cb) * bTarget
        let cm = muteTarget < muteGain ? cMuteDown : cMuteUp
        muteGain = cm * muteGain + (1 - cm) * muteTarget
        let lev = dbToLin(levelerGainDB - excessDB - duckDB - browserDuckDB) * muteGain
        l *= lev; r *= lev

        // 3) Kompressor (Stereo-gekoppelt, Soft-Knee 6 dB)
        var gr: Float = 0
        var gComp: Float = 1
        if compRatio > 1.01 || abs(makeup - 1) > 0.001 {
            let level = max(abs(l), abs(r))
            let c = level > env ? cAtt : cRel
            env = c * env + (1 - c) * level
            let over = linToDB(env) - compThresh
            let knee: Float = 6
            if 2 * over >= knee {
                gr = (1 / compRatio - 1) * over
            } else if 2 * over > -knee {
                let x = over + knee / 2
                gr = (1 / compRatio - 1) * x * x / (2 * knee)
            }
            gComp = dbToLin(gr) * makeup
        }

        // 4) Ausgangspegel + Limiter bei -3 dBFS, beides auf den um 5 ms verzögerten Ton
        let gOut = gComp * outGain
        let peak = max(abs(l), abs(r)) * gOut
        swap(&l, &delayL[delayPos]); swap(&r, &delayR[delayPos])
        delayPos += 1
        if delayPos >= delayLen { delayPos = 0 }
        l *= gOut; r *= gOut
        let ceiling: Float = 0.708                              // -3 dBFS: Spitzen straffer begrenzen
        let needed: Float = peak > ceiling ? ceiling / peak : 1
        if needed <= limHeld { limHeld = needed; limHoldCount = delayLen }
        else if limHoldCount > 0 { limHoldCount -= 1 }
        else { limHeld = needed }
        let target = limHeld
        let cl = target < limGain ? cLimAtt : cLimRel
        limGain = cl * limGain + (1 - cl) * target
        l = min(max(l * limGain, -ceiling), ceiling)
        r = min(max(r * limGain, -ceiling), ceiling)

        grMax = max(grMax, -gr - linToDB(limGain))
    }

    // MARK: Audio-Buffer

    private struct Channel {
        let ptr: UnsafeMutablePointer<Float>
        let stride: Int
        let frames: Int
    }

    /// Wird aus dem IOProc aufgerufen. Keine Allokationen, keine Locks.
    func process(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>) {
        let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outList = UnsafeMutableAudioBufferListPointer(output)

        // Tap-Kanäle finden: Der Tap ist Stereo und liegt am Ende der Eingangs-Streams
        // (davor können Eingänge des Ausgabegeräts liegen, z. B. bei Audio-Interfaces).
        var inL: Channel? = nil
        var inR: Channel? = nil
        var b = inList.count - 1
        while b >= 0 {
            let buf = inList[b]
            b -= 1
            guard let data = buf.mData, buf.mNumberChannels > 0 else { continue }
            let ch = Int(buf.mNumberChannels)
            let frames = Int(buf.mDataByteSize) / (MemoryLayout<Float>.size * ch)
            let p = data.assumingMemoryBound(to: Float.self)
            if ch >= 2 {
                inL = Channel(ptr: p, stride: ch, frames: frames)
                inR = Channel(ptr: p + 1, stride: ch, frames: frames)
                break
            } else if inR == nil {
                inR = Channel(ptr: p, stride: 1, frames: frames)
            } else {
                inL = Channel(ptr: p, stride: 1, frames: frames)
                break
            }
        }
        if inL == nil { inL = inR }

        // Ausgabe-Frames bestimmen
        var outFrames = Int.max
        for buf in outList where buf.mData != nil && buf.mNumberChannels > 0 {
            outFrames = min(outFrames, Int(buf.mDataByteSize) / (MemoryLayout<Float>.size * Int(buf.mNumberChannels)))
        }
        if outFrames == Int.max { return }

        guard let L = inL, let R = inR else {
            for buf in outList { if let d = buf.mData { memset(d, 0, Int(buf.mDataByteSize)) } }
            return
        }
        let frames = min(outFrames, L.frames, R.frames)

        // Parameter einmal pro Block lesen
        var p = shared.params.pointee
        let bypass = p.processingOn < 0.5

        // Werbung stumm schalten: Browser-Signal ist exakt; die Ton-Erkennung (Wiederholung,
        // Medien-Info) erst ab 85 % und mit Hysterese, damit der Film nicht flackert.
        if detectorMute { if p.adScore < 0.6 { detectorMute = false } }
        else if p.adScore >= 0.85 { detectorMute = true }
        let muteAds = p.adMuteOn > 0.5 && (p.browserAd > 0.5 || detectorMute)
        if p.adMuteOn > 0.5 { p.browserAd = 0 }   // im Stumm-Modus kein zusätzliches Absenken
        let muteTarget: Float = muteAds ? 0 : 1
        let sceneOn = p.sceneOn > 0.5 && !bypass

        // Szenen-Erkennung: Mono-Kopie des Originals an den Analyse-Thread (nie blockierend)
        let adOn = p.adDetectOn > 0.5 && !bypass
        if sceneOn || adOn {
            let n = min(frames, 8192)
            for i in 0..<n { monoScratch[i] = 0.5 * (L.ptr[i * L.stride] + R.ptr[i * R.stride]) }
            if sceneOn { shared.sceneRing.tryWrite(monoScratch, count: n) }
            if adOn { shared.adRing.tryWrite(monoScratch, count: n) }
        }
        // Ergebnisse weich nachführen: Action schnell rein (~0,3 s), langsam raus (~2 s),
        // Sprache/Musik über ~0,5–1,5 s – so springt die Regelung nie.
        let sc = shared.scene.pointee
        let useScene = sceneOn && sc.valid > 0.5
        let blockT = Float(frames) / fs
        @inline(__always) func follow(_ v: inout Float, _ target: Float, up: Float, down: Float) {
            let tau = target > v ? up : down
            v += (target - v) * (1 - expf(-blockT / tau))
        }
        follow(&scSpeech, useScene ? sc.speech : 0, up: 0.4, down: 1.0)
        follow(&scMusic, useScene ? sc.music : 0, up: 0.5, down: 1.5)
        // Wird nach der Action wieder klar gesprochen, die Absenkung zügig aufheben
        let speechBack = sc.speech > 0.5 && sc.action < 0.2
        // Klassifizierer ist bei Film-Mischungen oft nur zu 30–60 % sicher → Action-Wert verstärken
        follow(&scAction, useScene ? min(1.6 * sc.action, 1) : 0, up: 0.15, down: speechBack ? 0.4 : 2.5)

        // Dialog-Anhebung nur, wenn Sprache erkannt wird – nicht bei Musik oder Geräuschen.
        // Ohne Szenen-Erkennung wirkt der Regler wie bisher dauerhaft.
        let speechW = min(max(scSpeech * (1 - 0.6 * scMusic), 0), 1)
        speechNow = speechW; sceneValid = useScene; adSilenced = muteAds
        let rawBoost = useScene ? p.dialogBoostDB * min(1.25 * speechW, 1) : p.dialogBoostDB
        let boost = (min(rawBoost, 10) * 4).rounded() / 4      // 0,25-dB-Schritte
        p.dialogBoostDB = boost
        if boost != lastBoost {
            presence.setPeaking(f0: 2200, q: 0.8, gainDB: boost, fs: fs)
            lowShelf.setLowShelf(f0: 120, gainDB: -0.75 * boost, fs: fs)
            lastBoost = boost
        }
        // Ballerszenen dämpfen. Der Regler "Ballerszenen dämpfen" (0…1) bestimmt alles:
        //  • Kompressor immer aktiv (auch ohne Erkennung): bis 10:1, setzt knapp über Dialog-Lautheit ein
        //  • bei erkannten Schüssen/Explosionen: Schwelle bis 8 dB tiefer, Verhältnis höher und
        //    zusätzlich bis zu 8 dB Absenkung der ganzen Szene
        let night = min(max(p.nightMode, 0), 1)
        let actionAmt = scAction * night
        let strength = min(night + 0.5 * actionAmt, 1)
        let compRatio = 1 + 9 * strength                        // 1:1 … 10:1
        let compThresh = p.targetDB + 11 - 8 * night - 8 * actionAmt   // relativ zur Ziel-Lautheit
        let actionDuckDB = 8 * actionAmt
        // Musik (ohne Sprache darüber) bis zu 4 dB leiser; kein pauschales Anheben des Gesamttons
        let musicDuckDB = 4 * min(max(scMusic - 0.7 * scSpeech, 0), 1)
        // Make-up nur bei erkannter Sprache: gleicht die Kompression der Dialoge aus, hebt aber
        // Musik/Geräusche nicht an.
        let dialogMakeupDB = 4 * night * speechW
        let makeup = dbToLin(dialogMakeupDB - actionDuckDB - musicDuckDB)
        let outGain = dbToLin(p.outputGainDB)

        var inPeak: Float = 0, outPeak: Float = 0, grMax: Float = 0
        var inSum: Float = 0, outSum: Float = 0

        for i in 0..<frames {
            var l = L.ptr[i * L.stride]
            var r = R.ptr[i * R.stride]
            inPeak = max(inPeak, max(abs(l), abs(r)))
            inSum += 0.5 * (l * l + r * r)

            if !bypass {
                processFrame(&l, &r, p, compRatio: compRatio, compThresh: compThresh,
                             makeup: makeup, outGain: outGain, muteTarget: muteTarget, grMax: &grMax)
            }
            outPeak = max(outPeak, max(abs(l), abs(r)))
            outSum += 0.5 * (l * l + r * r)

            // In alle Ausgabekanäle schreiben (gerade = links, ungerade = rechts)
            var chIndex = 0
            for buf in outList {
                guard let d = buf.mData else { continue }
                let ch = Int(buf.mNumberChannels)
                let o = d.assumingMemoryBound(to: Float.self)
                for c in 0..<ch {
                    o[i * ch + c] = (chIndex + c) % 2 == 0 ? l : r
                }
                chIndex += ch
            }
        }

        // Rest (falls Eingang kürzer) mit Stille füllen
        if frames < outFrames {
            for buf in outList {
                guard let d = buf.mData else { continue }
                let ch = Int(buf.mNumberChannels)
                let o = d.assumingMemoryBound(to: Float.self)
                for k in (frames * ch)..<(outFrames * ch) { o[k] = 0 }
            }
        }

        // Pegelanzeige aktualisieren
        let m = shared.meters
        m.pointee.inputDB = linToDB(inPeak)
        m.pointee.outputDB = linToDB(outPeak)
        m.pointee.compressionDB = bypass ? 0 : grMax
        m.pointee.levelerDB = bypass ? 0 : levelerGainDB - excessDB - duckDB - browserDuckDB
        m.pointee.loudSegment = (!bypass && inLoudSegment) ? 1 : 0
        m.pointee.sceneSpeech = scSpeech
        m.pointee.sceneMusic = scMusic
        m.pointee.sceneAction = scAction
        m.pointee.sceneActive = useScene ? 1 : 0
        m.pointee.effectiveBoostDB = bypass ? 0 : boost
        m.pointee.sampleRate = fs
        m.pointee.adMuted = (!bypass && muteAds) ? 1 : 0
        m.pointee.actionDuckDB = bypass ? 0 : actionDuckDB
        m.pointee.musicDuckDB = bypass ? 0 : musicDuckDB
        m.pointee.loudDuckDB = bypass ? 0 : duckDB

        // Transparent-Modus: vollständiges Messpaket in den Ring (feste Größe, keine Allokation)
        let n = Float(max(frames, 1))
        var f = MeterFrame()
        f.frames = Float(frames)
        f.inPeakDB = linToDB(inPeak)
        f.outPeakDB = linToDB(outPeak)
        f.inRMSDB = powToDB(inSum / n)
        f.outRMSDB = powToDB(outSum / n)
        f.compressionDB = bypass ? 0 : grMax
        f.levelerDB = bypass ? 0 : levelerGainDB - excessDB
        f.adDuckDB = bypass ? 0 : duckDB
        f.actionDuckDB = bypass ? 0 : actionDuckDB
        f.browserDuckDB = bypass ? 0 : browserDuckDB
        f.browserAd = muteAds ? 1 : p.browserAd
        f.boostDB = bypass ? 0 : boost
        f.compRatio = bypass ? 1 : compRatio
        f.compThreshDB = compThresh
        f.loudSegment = (!bypass && inLoudSegment) ? 1 : 0
        f.speech = scSpeech; f.music = scMusic; f.action = scAction
        f.rawSpeech = useScene ? sc.speech : 0
        f.rawMusic = useScene ? sc.music : 0
        f.rawAction = useScene ? sc.action : 0
        f.sceneActive = useScene ? 1 : 0
        f.bypass = bypass ? 1 : 0
        shared.meterRing.tryWrite(f)
    }
}

import Foundation
import AVFoundation
import SoundAnalysis
import os

// MARK: - Szenen-Erkennung mit Apples eingebautem Ton-Klassifizierer (SoundAnalysis)
//
//   Audio-Thread ──(Mono, try-lock, keine Allokation)──► Ringpuffer
//                                                          │ alle 100 ms
//                                                          ▼
//                                       Analyse-Queue: SNAudioStreamAnalyzer (on-device)
//                                                          │ ~alle 0,4 s
//                                                          ▼
//                                     SharedState.scene (Sprache / Musik / Action, 0…1)
//                                                          │
//                                                          ▼
//                                  Processor glättet die Werte und passt die Regelung an
//
// Der Audio-Thread wartet nie: Ist der Ringpuffer gerade gesperrt, werden die Samples dieses
// Blocks einfach nicht analysiert (für die Klassifizierung völlig egal).

/// Ergebnis der Klassifizierung, wird vom Analyse-Thread geschrieben und vom Audio-Thread gelesen.
struct SceneInfo {
    var speech: Float = 0
    var music: Float = 0
    var action: Float = 0      // Schüsse, Explosionen, Feuerwerk, Schreie …
    var valid: Float = 0       // 1 = es liegen aktuelle Ergebnisse vor
}

/// Lock-freier (für den Schreiber) Ringpuffer für Mono-Samples.
final class SampleRing: @unchecked Sendable {
    let capacity: Int
    private let data: UnsafeMutablePointer<Float>
    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private var writePos = 0
    private var available = 0

    init(capacity: Int) {
        self.capacity = capacity
        data = .allocate(capacity: capacity)
        data.initialize(repeating: 0, count: capacity)
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
    }
    deinit {
        data.deallocate()
        lock.deallocate()
    }

    /// Audio-Thread: blockiert nie. Gibt false zurück, wenn der Puffer gerade gelesen wird.
    @discardableResult
    func tryWrite(_ src: UnsafePointer<Float>, count: Int) -> Bool {
        guard os_unfair_lock_trylock(lock) else { return false }
        for i in 0..<count {
            data[writePos] = src[i]
            writePos += 1
            if writePos == capacity { writePos = 0 }
        }
        available = min(available + count, capacity)
        os_unfair_lock_unlock(lock)
        return true
    }

    /// Analyse-Thread: holt alles Neue (höchstens `max` Samples) in `dst`.
    func read(into dst: UnsafeMutablePointer<Float>, max: Int) -> Int {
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

    func clear() {
        os_unfair_lock_lock(lock)
        available = 0
        os_unfair_lock_unlock(lock)
    }
}

/// Speist den Ringpuffer in Apples Klassifizierer und schreibt die Ergebnisse in `SharedState.scene`.
final class SceneAnalyzer: NSObject, SNResultsObserving, @unchecked Sendable {
    private let shared: SharedState
    private let ring: SampleRing
    private let queue = DispatchQueue(label: "volumizer.scene", qos: .utility)
    private var analyzer: SNAudioStreamAnalyzer?
    private var timer: DispatchSourceTimer?
    private var format: AVAudioFormat?
    private var framePosition: AVAudioFramePosition = 0
    private var buffer: AVAudioPCMBuffer?
    private var lastResult = Date.distantPast
    private var sampleTap: ((UnsafePointer<Float>, Int, Double, SceneInfo) -> Void)?

    /// laya-Experiment: bekommt dieselben Samples wie der Klassifizierer (auf der Analyse-Queue).
    func setSampleTap(_ tap: ((UnsafePointer<Float>, Int, Double, SceneInfo) -> Void)?) {
        queue.async { [self] in sampleTap = tap }
    }

    init(shared: SharedState, ring: SampleRing) {
        self.shared = shared
        self.ring = ring
    }

    func start(sampleRate: Double) {
        queue.async { [self] in
            stopOnQueue()
            guard let fmt = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
                  let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(ring.capacity))
            else { return }
            do {
                let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
                request.windowDuration = CMTime(seconds: 1.5, preferredTimescale: 48_000)
                request.overlapFactor = 0.75                        // neues Ergebnis etwa alle 0,4 s
                let a = SNAudioStreamAnalyzer(format: fmt)
                try a.add(request, withObserver: self)
                analyzer = a
            } catch {
                NSLog("Volumizer: Szenen-Erkennung nicht verfügbar: \(error)")
                return
            }
            format = fmt
            buffer = buf
            framePosition = 0
            ring.clear()

            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + 0.1, repeating: 0.1)
            t.setEventHandler { [weak self] in self?.pump() }
            t.resume()
            timer = t
        }
    }

    func stop() {
        queue.async { [self] in stopOnQueue() }
    }

    private func stopOnQueue() {
        timer?.cancel()
        timer = nil
        analyzer?.removeAllRequests()
        analyzer = nil
        buffer = nil
        shared.scene.pointee = SceneInfo()
    }

    /// Alle 100 ms: neue Samples an den Klassifizierer geben.
    private func pump() {
        guard let analyzer, let buffer, let dst = buffer.floatChannelData?[0] else { return }
        let n = ring.read(into: dst, max: Int(buffer.frameCapacity))
        if n > 0 {
            buffer.frameLength = AVAudioFrameCount(n)
            analyzer.analyze(buffer, atAudioFramePosition: framePosition)
            framePosition += AVAudioFramePosition(n)
            if let sampleTap, let format {
                sampleTap(dst, n, format.sampleRate, shared.scene.pointee)
            }
        }
        // Keine Ergebnisse mehr (z. B. Szenen-Erkennung aus / Stille)? Dann neutral werden.
        if Date().timeIntervalSince(lastResult) > 2 {
            shared.scene.pointee.valid = 0
        }
    }

    // MARK: SNResultsObserving

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let r = result as? SNClassificationResult else { return }
        func c(_ id: String) -> Float { Float(r.classification(forIdentifier: id)?.confidence ?? 0) }

        let speech = max(c("speech"), 0.6 * c("shout"))
        let music = max(c("music"), c("singing"), c("choir_singing"))
        let action = max(c("gunshot_gunfire"), c("artillery_fire"), c("boom"),
                         c("fireworks"), c("firecracker"), c("glass_breaking"),
                         0.7 * c("screaming"))
        var s = SceneInfo()
        s.speech = speech
        s.music = music
        s.action = action
        s.valid = 1
        shared.scene.pointee = s
        lastResult = Date()
    }

    func request(_ request: SNRequest, didFailWithError error: Error) {
        NSLog("Volumizer: Szenen-Erkennung Fehler: \(error)")
        shared.scene.pointee = SceneInfo()
    }
}

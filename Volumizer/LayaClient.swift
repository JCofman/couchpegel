import Foundation
import CoreGraphics

// MARK: - laya-Experiment: Werbung am Standbild erkennen (nur Anzeige, steuert nichts)
//
//   FrameGrabber: alle 2 s ein 448-px-Bild + zwei billige Zahlen (Helligkeit, Änderung)
//        │  laya sieht nur hin, wenn sich etwas tut:
//        │    • Bild wird nach Schwarz (DRM-Film) wieder sichtbar
//        │    • deutlicher Szenenwechsel (höchstens alle 6 s)
//        │    • sonst eine Kontrolle alle 45 s
//        │  Ist Werbung sicher erkannt, keine Szenenwechsel-Prüfungen mehr (Werbung schneidet ständig),
//        │  nur noch Kontrolle alle 30 s; schwarzes Bild = Film ist zurück.
//        ▼
//   tools/laya-sidecar/sidecar.py (Python, eigener Prozess): Bild + Geräuschwerte → werbung / film
//        ▼
//   AppModel → Debug-Zeile im Menü
//
// Kein Ton, kein Whisper: der Audio-Pfad ist gar nicht beteiligt.

struct LayaResult: Equatable {
    var choice = ""
    var adProbability = 0.0
    var abstain = false
    var ms = 0
    var reason = ""                 // warum laya diesmal hingesehen hat
    var at = Date()

    static func == (a: LayaResult, b: LayaResult) -> Bool { a.at == b.at }
}

/// Was der Bild-Wächter gerade sieht (ändert sich alle 2 s, auch ohne laya-Prüfung).
struct LayaFrameInfo: Equatable {
    var state = "aus"                         // ok / schwarz / fehlt / aus / keine Erlaubnis
    var visibleSinceBlack: TimeInterval?      // Bild sichtbar, war vor so vielen s noch schwarz
    var checksLastMinute = 0
    var adSure = false
}

final class LayaClient: @unchecked Sendable {
    /// Werden auf dem Main-Thread aufgerufen.
    var onStatus: ((String) -> Void)?
    var onResult: ((LayaResult) -> Void)?
    var onFrameInfo: ((LayaFrameInfo) -> Void)?
    /// Aktuelle Geräuschwerte von Apples SoundAnalysis (billig, wird nur beim Senden gelesen).
    var sounds: (() -> SceneInfo)?

    static let cutThreshold = 0.10            // mittlere Helligkeitsänderung der 16×9-Miniatur
    static let minGapAfterCut: TimeInterval = 6
    static let heartbeat: TimeInterval = 45
    static let heartbeatDuringAd: TimeInterval = 30

    private let queue = DispatchQueue(label: "volumizer.laya")
    private var process: Process?
    private var stdin: FileHandle?
    private var lineBuffer = Data()
    private var ready = false
    private var busy = false

    // Auslöser (nur auf `queue`)
    private var lastState: FrameState = .aus
    private var lastBlack: Date?
    private var lastCheck: Date?
    private var pendingReason = ""
    private var checkTimes: [Date] = []
    private var adSure = false

    static func sidecarDirectory() -> URL? {
        let fm = FileManager.default
        // Nur im gebauten Projekt (<Projekt>/build/Couchpegel.app → <Projekt>/tools/laya-sidecar). Das Programm
        // dort erbt Volumizers Erlaubnis für Ton und Bildschirm, darum kein frei wählbarer Ordner.
        let build = Bundle.main.bundleURL.deletingLastPathComponent()
        guard build.lastPathComponent == "build" else { return nil }
        let dir = build.deletingLastPathComponent().appendingPathComponent("tools/laya-sidecar")
        return fm.fileExists(atPath: dir.appendingPathComponent(".venv/bin/python").path) ? dir : nil
    }

    func start() {
        queue.async { [self] in
            guard process == nil else { return }
            guard let dir = Self.sidecarDirectory() else {
                status("Sidecar nicht gefunden (tools/laya-sidecar/.venv fehlt)")
                return
            }
            let p = Process()
            p.executableURL = dir.appendingPathComponent(".venv/bin/python")
            p.arguments = ["-I", dir.appendingPathComponent("sidecar.py").path]
            p.currentDirectoryURL = dir
            var env = ProcessInfo.processInfo.environment
            env["PYTHONUNBUFFERED"] = "1"
            env["TOKENIZERS_PARALLELISM"] = "false"
            env["HF_HUB_DISABLE_TELEMETRY"] = "1"
            p.environment = env

            let inPipe = Pipe(), outPipe = Pipe()
            p.standardInput = inPipe
            p.standardOutput = outPipe
            p.standardError = Self.logHandle()
            outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
                let d = h.availableData
                guard let self, !d.isEmpty else { return }
                self.queue.async { self.consume(d) }
            }
            p.terminationHandler = { [weak self] proc in
                guard let self else { return }
                self.queue.async {
                    guard self.process === proc else { return }
                    self.process = nil
                    self.ready = false
                    self.busy = false
                    self.status("Sidecar beendet (Code \(proc.terminationStatus)) – Log: ~/Library/Logs/Volumizer-laya.log")
                }
            }
            do {
                try p.run()
            } catch {
                status("Start fehlgeschlagen: \(error.localizedDescription)")
                return
            }
            process = p
            stdin = inPipe.fileHandleForWriting
            ready = false
            busy = false
            resetTriggers()
            status("startet …")
        }
    }

    func stop() {
        queue.async { [self] in
            guard let p = process else { return }
            process = nil
            try? stdin?.close()
            stdin = nil
            p.terminate()
            ready = false
            busy = false
        }
    }

    private func resetTriggers() {
        lastState = .aus; lastBlack = nil; lastCheck = nil; checkTimes = []; adSure = false
    }

    /// Vom FrameGrabber nach jedem Bild aufgerufen.
    func handle(frame: GrabbedFrame) {
        queue.async { [self] in
            let now = Date()
            let prev = lastState
            lastState = frame.state
            checkTimes.removeAll { now.timeIntervalSince($0) > 60 }
            if frame.state == .schwarz {
                lastBlack = now
                adSure = false                    // schwarz = Film unter Kopierschutz ist zurück
            }
            defer { publishInfo(now) }
            guard frame.state == .ok, let image = frame.image, process != nil, ready, !busy else { return }

            let since = lastCheck.map { now.timeIntervalSince($0) } ?? .infinity
            var reason: String?
            if prev != .ok && prev != .aus {
                reason = prev == .schwarz ? "Bild wieder sichtbar" : "Bild wieder da"
            } else if lastCheck == nil {
                reason = "erstes Bild"
            } else if adSure {
                if since >= Self.heartbeatDuringAd { reason = "Kontrolle (Werbung läuft)" }
            } else if frame.change > Self.cutThreshold && since >= Self.minGapAfterCut {
                reason = "Szenenwechsel"
            } else if since >= Self.heartbeat {
                reason = "Kontrolle"
            }
            guard let reason, let jpeg = FrameGrabber.jpeg(image) else { return }
            send(jpeg, reason: reason, now: now)
        }
    }

    private func publishInfo(_ now: Date) {
        var info = LayaFrameInfo()
        info.state = lastState.rawValue
        if lastState == .ok, let lastBlack { info.visibleSinceBlack = now.timeIntervalSince(lastBlack) }
        info.checksLastMinute = checkTimes.count
        info.adSure = adSure
        DispatchQueue.main.async { [weak self] in self?.onFrameInfo?(info) }
    }

    private func send(_ jpeg: Data, reason: String, now: Date) {
        guard let stdin else { return }
        let s = sounds?() ?? SceneInfo()
        var sounds: [String: Double] = [:]
        if s.valid > 0.5 {
            sounds = ["speech": Double(s.speech), "music": Double(s.music), "action": Double(s.action)]
        }
        let head: [String: Any] = ["img": jpeg.count, "sounds": sounds]
        guard var data = try? JSONSerialization.data(withJSONObject: head) else { return }
        data.append(0x0A)
        data.append(jpeg)
        busy = true
        lastCheck = now
        pendingReason = reason
        checkTimes.append(now)
        do {
            try stdin.write(contentsOf: data)
        } catch {
            busy = false
            status("Senden fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    private func consume(_ d: Data) {
        lineBuffer.append(d)
        while let nl = lineBuffer.firstIndex(of: 0x0A) {
            let line = lineBuffer[lineBuffer.startIndex..<nl]
            lineBuffer.removeSubrange(lineBuffer.startIndex...nl)
            guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            handle(obj)
        }
    }

    private func handle(_ obj: [String: Any]) {
        if let s = obj["status"] as? String {
            if s == "bereit" {
                ready = true
                let load = (obj["load_s"] as? Double).map { String(format: " · geladen in %.0f s", $0) } ?? ""
                status("bereit (\(obj["device"] as? String ?? "?"))\(load)")
            } else {
                status(s)
            }
            return
        }
        busy = false
        if let e = obj["error"] as? String {
            status("Fehler: \(e)")
            return
        }
        var r = LayaResult()
        r.choice = obj["choice"] as? String ?? "?"
        r.abstain = obj["abstain"] as? Bool ?? false
        r.ms = obj["ms"] as? Int ?? 0
        r.adProbability = (obj["probabilities"] as? [String: Double])?["werbung"] ?? 0
        r.reason = pendingReason
        adSure = r.choice == "werbung" && r.adProbability >= 0.7 && !r.abstain
        DispatchQueue.main.async { [weak self] in self?.onResult?(r) }
        publishInfo(Date())
    }

    private func status(_ s: String) {
        DispatchQueue.main.async { [weak self] in self?.onStatus?(s) }
    }

    private static func logHandle() -> FileHandle {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Volumizer-laya.log")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        return (try? FileHandle(forWritingTo: url)) ?? FileHandle.nullDevice
    }
}

import Foundation

// MARK: - laya-Experiment (nur Anzeige, steuert nichts)
//
//   SceneAnalyzer-Queue (nicht Echtzeit) ── Mono-Samples ──► LayaClient sammelt ~6 s
//                                                              │ wenn der Sidecar frei ist
//                                                              ▼
//                       tools/laya-sidecar/sidecar.py (Python, eigener Prozess, stdin/stdout)
//                       Whisper-Transkript + Apple-Geräuschwerte → laya choice-Frage
//                                                              │ JSON-Zeile
//                                                              ▼
//                                              AppModel.laya → Debug-Zeile im Menü
//
// Der Audio-Thread merkt davon nichts: die Samples kommen aus dem Ringpuffer der Szenen-Erkennung.

struct LayaResult: Equatable {
    var choice = ""
    var probabilities: [(String, Double)] = []
    var abstain = false
    var route = ""
    var transcript = ""
    var latencyMS = 0
    var asrMS = 0
    // Bild + Ton (Standbild der Szene)
    var frame = "aus"                         // ok / schwarz / fehlt / aus / keine Erlaubnis
    var imageChoice: String?
    var imageProbabilities: [(String, Double)] = []
    var imageAbstain = false
    var imageMS = 0
    var imageError: String?
    var at = Date()

    static func == (a: LayaResult, b: LayaResult) -> Bool { a.at == b.at }
}

final class LayaClient: @unchecked Sendable {
    /// Wird auf dem Main-Thread aufgerufen.
    var onStatus: ((String) -> Void)?
    var onResult: ((LayaResult) -> Void)?
    /// Liefert das letzte Standbild der Szene (optional).
    var frames: FrameGrabber?

    static let windowSeconds = 6.0

    private let queue = DispatchQueue(label: "volumizer.laya")
    private var process: Process?
    private var stdin: FileHandle?
    private var lineBuffer = Data()
    private var ready = false
    private var busy = false

    // Nur auf `queue`
    private var samples: [Float] = []
    private var sampleRate = 48_000.0
    private var sceneSum = SceneInfo()
    private var sceneCount = 0

    static func sidecarDirectory() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let env = ProcessInfo.processInfo.environment["VOLUMIZER_LAYA_DIR"] {
            candidates.append(URL(fileURLWithPath: env))
        }
        // build/Volumizer.app → Projektordner/tools/laya-sidecar
        let project = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        candidates.append(project.appendingPathComponent("tools/laya-sidecar"))
        return candidates.first { fm.fileExists(atPath: $0.appendingPathComponent(".venv/bin/python").path) }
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
            samples.removeAll(keepingCapacity: true)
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
            samples.removeAll()
        }
    }

    /// Von der Szenen-Analyse-Queue aufgerufen (nicht vom Audio-Thread).
    func feed(_ ptr: UnsafePointer<Float>, count: Int, sampleRate sr: Double, scene: SceneInfo) {
        let copy = Array(UnsafeBufferPointer(start: ptr, count: count))
        queue.async { [self] in
            guard process != nil, ready else { return }
            if sr != sampleRate { sampleRate = sr; samples.removeAll() }
            samples.append(contentsOf: copy)
            if scene.valid > 0.5 {
                sceneSum.speech += scene.speech
                sceneSum.music += scene.music
                sceneSum.action += scene.action
                sceneCount += 1
            }
            let need = Int(Self.windowSeconds * sampleRate)
            if samples.count >= need {
                if !busy { send(Array(samples.suffix(need))) }
                samples.removeAll(keepingCapacity: true)   // läuft der Sidecar noch, fällt dieses Fenster weg
                sceneSum = SceneInfo()
                sceneCount = 0
            }
        }
    }

    private func send(_ window: [Float]) {
        guard let stdin else { return }
        let n = Float(max(sceneCount, 1))
        let sounds: [String: Double] = [
            "speech": Double(sceneSum.speech / n),
            "music": Double(sceneSum.music / n),
            "action": Double(sceneSum.action / n),
        ]
        let (jpeg, frameState) = frames?.latest() ?? (nil, .aus)
        let head: [String: Any] = ["sr": Int(sampleRate), "n": window.count, "sounds": sounds,
                                   "img": jpeg?.count ?? 0, "frame": frameState.rawValue]
        guard var data = try? JSONSerialization.data(withJSONObject: head) else { return }
        data.append(0x0A)
        window.withUnsafeBufferPointer { data.append(Data(buffer: $0)) }   // float32 little endian
        if let jpeg { data.append(jpeg) }
        busy = true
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
        r.route = obj["route"] as? String ?? ""
        r.transcript = obj["transcript"] as? String ?? ""
        r.latencyMS = obj["latency_ms"] as? Int ?? 0
        r.asrMS = obj["asr_ms"] as? Int ?? 0
        let probs = obj["probabilities"] as? [String: Double] ?? [:]
        r.probabilities = probs.sorted { $0.value > $1.value }
        r.frame = obj["frame"] as? String ?? "aus"
        if let img = obj["image"] as? [String: Any] {
            r.imageError = img["error"] as? String
            r.imageChoice = img["choice"] as? String
            r.imageAbstain = img["abstain"] as? Bool ?? false
            r.imageMS = img["ms"] as? Int ?? 0
            r.imageProbabilities = (img["probabilities"] as? [String: Double] ?? [:]).sorted { $0.value > $1.value }
        }
        DispatchQueue.main.async { [weak self] in self?.onResult?(r) }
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

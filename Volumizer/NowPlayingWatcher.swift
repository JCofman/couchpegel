import Foundation

// MARK: - Werbe-Erkennung, Idee 4: Medien-Infos von macOS ("Läuft gerade")
//
// Manche Player melden bei Werbung einen anderen Titel oder eine andere Länge (z. B. 30 s statt
// 2 h). Diese Infos liegen im privaten Framework MediaRemote. Seit macOS 15.4 bekommen normale
// Apps dort nichts mehr (Berechtigungsprüfung im mediaremoted). Apples eigenes `osascript` darf
// aber noch lesen: Wir starten es mit einem kleinen JavaScript-Skript (JXA), das jede Sekunde eine
// JSON-Zeile ausgibt. Nach 60 Zeilen beendet sich das Skript und wird neu gestartet (bleibt frisch).
// Kostet praktisch nichts. Funktioniert nicht bei jedem Player (Chrome meldet z. B. bei Netflix
// nur „Netflix“); wenn Apple das ganz abdreht, bleibt das Signal einfach still.

struct NowPlayingInfo: Equatable {
    var app: String = ""
    var title: String = ""
    var artist: String = ""
    var duration: Double = 0
    var rate: Double = 0
    var available = false
}

final class NowPlayingWatcher: @unchecked Sendable {
    private var process: Process?
    private var buffer = Data()
    private var running = false
    private let queue: DispatchQueue
    var onInfo: ((NowPlayingInfo) -> Void)?       // auf `queue`
    private(set) var lastError: String?

    init(queue: DispatchQueue) { self.queue = queue }

    private static let script = """
    ObjC.import('Foundation');
    const MR = $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework/');
    MR.load;
    const Req = $.NSClassFromString('MRNowPlayingRequest');
    for (let i = 0; i < 60; i++) {
      let out = {};
      try {
        const info = Req.localNowPlayingItem.nowPlayingInfo;
        if (info && !info.isNil()) {
          const g = k => { const v = info.valueForKey(k); return (!v || v.isNil()) ? null : ObjC.deepUnwrap(v); };
          out.title = g('kMRMediaRemoteNowPlayingInfoTitle');
          out.artist = g('kMRMediaRemoteNowPlayingInfoArtist');
          out.duration = g('kMRMediaRemoteNowPlayingInfoDuration');
          out.rate = g('kMRMediaRemoteNowPlayingInfoPlaybackRate');
          try { out.app = ObjC.unwrap(Req.localNowPlayingPlayerPath.client.displayName); } catch (e) {}
        }
      } catch (e) { out.err = String(e); }
      console.log(JSON.stringify(out));
      delay(1);
    }
    """

    func start() {
        queue.async { [self] in
            guard !running else { return }
            running = true
            if process == nil { launch() }
        }
    }

    func stop() {
        queue.async { [self] in
            running = false
            process?.terminate()
            process = nil
        }
    }

    private func launch() {
        guard running else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-l", "JavaScript", "-e", NowPlayingWatcher.script]
        let pipe = Pipe()
        p.standardError = pipe                       // console.log von JXA landet auf stderr
        p.standardOutput = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard let self, !d.isEmpty else { return }
            self.queue.async { self.consume(d) }
        }
        p.terminationHandler = { [weak self] ended in
            pipe.fileHandleForReading.readabilityHandler = nil
            guard let self else { return }
            self.queue.asyncAfter(deadline: .now() + 0.5) {
                // Nur den eigenen, aktuellen Prozess ersetzen (sonst laufen nach Stopp/Start zwei Schleifen)
                guard self.running, self.process === ended else { return }
                self.process = nil
                self.launch()
            }
        }
        do {
            try p.run()
            process = p
        } catch {
            lastError = L("osascript nicht startbar")
            running = false
        }
    }

    private func consume(_ d: Data) {
        buffer.append(d)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<nl)
            buffer.removeSubrange(buffer.startIndex...nl)
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            var info = NowPlayingInfo()
            if let e = obj["err"] as? String { lastError = e } else { lastError = nil }
            info.title = obj["title"] as? String ?? ""
            info.artist = obj["artist"] as? String ?? ""
            info.app = obj["app"] as? String ?? ""
            info.duration = (obj["duration"] as? NSNumber)?.doubleValue ?? 0
            info.rate = (obj["rate"] as? NSNumber)?.doubleValue ?? 0
            info.available = !info.title.isEmpty || info.duration > 0
            onInfo?(info)
        }
    }
}

/// Wertet die Medien-Infos aus: Abweichung vom "Hauptinhalt" (lang, stabil) → Werbung.
struct NowPlayingAdLogic {
    private(set) var baseline: NowPlayingInfo?
    private var candidate: NowPlayingInfo?
    private var candidateSince = Date()
    private(set) var score: Float = 0
    private(set) var reason = ""
    private(set) var current = NowPlayingInfo()

    private static let adWords = ["werbung", "anzeige", "advertisement", "sponsored", "gesponsert", "ad break", "commercial"]

    mutating func update(_ info: NowPlayingInfo) {
        current = info
        guard info.available else { score = 0; reason = L("keine Medien-Infos"); return }
        let lower = (info.title + " " + info.artist).lowercased()
        if NowPlayingAdLogic.adWords.contains(where: { lower.contains($0) }) || lower.hasPrefix("ad ") || lower == "ad" {
            score = 1; reason = L("Titel: „%@“", info.title); return
        }
        // Stabilen Zustand als neuen Hauptinhalt übernehmen (≥ 60 s gleich und lang, oder ≥ 5 min gleich)
        if candidate.map({ same($0, info) }) != true { candidate = info; candidateSince = Date() }
        let stable = Date().timeIntervalSince(candidateSince)
        if baseline == nil || baseline!.app != info.app
            || (baseline!.duration < 600 && info.duration >= 600)      // Vorspann-Werbung war zuerst da
            || (stable > 60 && info.duration >= 600) || stable > 300 {
            if baseline.map({ same($0, info) }) != true {
                baseline = info
            }
        }
        guard let b = baseline else { return }
        if same(b, info) { score = 0; reason = L("Hauptinhalt"); return }

        let titleChanged = info.title != b.title
        let durChanged = abs(info.duration - b.duration) > max(10, 0.05 * b.duration)
        // Eindeutig nur: Mitten in einem langen Film meldet der Player plötzlich etwas in Spotlänge.
        // Sonst (kurze Clips, Playlists) wäre jedes nächste kurze Video „Werbung“.
        if b.duration >= 600 && info.duration >= 5 && info.duration <= 75 {
            score = 0.95; reason = L("%lld s statt %lld min", Int(info.duration), Int(b.duration / 60))
        } else if titleChanged || durChanged {
            score = info.duration >= 600 ? 0 : 0.3; reason = titleChanged ? L("anderer Titel: „%@“", info.title) : L("andere Länge: %lld s", Int(info.duration))
        } else {
            score = 0; reason = L("Hauptinhalt")
        }
    }

    private func same(_ a: NowPlayingInfo, _ b: NowPlayingInfo) -> Bool {
        a.app == b.app && a.title == b.title && abs(a.duration - b.duration) <= max(2, 0.01 * a.duration)
    }

    mutating func reset() { baseline = nil; candidate = nil; score = 0; reason = "" }
}

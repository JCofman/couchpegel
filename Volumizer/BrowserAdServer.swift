import Foundation
import Network

/// Meldung der Browser-Erweiterung (browser-extension/): ein Tab zeigt gerade Werbung oder nicht.
struct BrowserAdReport: Decodable {
    var tab: String          // eindeutige Tab-Kennung der Erweiterung
    var site: String         // youtube, primevideo, netflix
    var ad: Bool
    var reason: String?      // welcher Hinweis gegriffen hat (z. B. ".ad-showing")
    var title: String?
    var playing: Bool?       // läuft im Tab gerade ein Video?
    var trusted: Bool?       // Erkennung auf dieser Seite nachweislich zuverlässig
}

struct BrowserTabState: Identifiable {
    var id: String { tab }
    var tab: String
    var site: String
    var ad: Bool
    var reason: String
    var title: String
    var lastSeen: Date
    var adSince: Date?
    var noAdCertain = false  // Video läuft, verlässlich ohne Werbung
}

/// Kleiner HTTP-Server nur auf 127.0.0.1:47823. Die Erweiterung schickt
/// `POST /ad` mit JSON (BrowserAdReport) – bei jeder Änderung und alle 2 s als Lebenszeichen.
/// `GET /status` liefert den aktuellen Zustand (zum Testen mit curl).
/// Alle Rückrufe laufen auf der Main-Queue.
final class BrowserAdServer {
    static let port: UInt16 = 47823

    var onReport: ((BrowserAdReport) -> Void)?
    var statusJSON: (() -> String)?
    private(set) var listening = false
    private(set) var lastError: String?

    private var listener: NWListener?

    func start() {
        guard listener == nil else { return }
        do {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
            params.allowLocalEndpointReuse = true
            let l = try NWListener(using: params)
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.stateUpdateHandler = { [weak self, weak l] state in
                switch state {
                case .ready:
                    self?.listening = true; self?.lastError = nil
                case .failed(let e):
                    self?.listening = false; self?.lastError = "\(e)"
                    l?.cancel(); self?.listener = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self?.start() }
                default: break
                }
            }
            l.start(queue: .main)
            listener = l
        } catch {
            lastError = error.localizedDescription
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        listening = false
    }

    // MARK: HTTP (minimal)

    private func accept(_ c: NWConnection) {
        c.start(queue: .main)
        read(c, buffer: Data())
    }

    private func read(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, done, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if buf.count > 256 * 1024 || error != nil { c.cancel(); return }
            if let req = Self.parse(buf) {
                self.handle(req, on: c)
            } else if done {
                c.cancel()
            } else {
                self.read(c, buffer: buf)
            }
        }
    }

    private struct Request { var method: String; var path: String; var body: Data }

    /// Gibt eine Anfrage zurück, sobald Kopf und (laut Content-Length) Körper vollständig sind.
    private static func parse(_ d: Data) -> Request? {
        guard let headEnd = d.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        guard let head = String(data: d[..<headEnd.lowerBound], encoding: .utf8) else { return nil }
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ") ?? []
        guard parts.count >= 2 else { return nil }
        var length = 0
        for line in lines.dropFirst() {
            let kv = line.split(separator: ":", maxSplits: 1)
            if kv.count == 2, kv[0].lowercased() == "content-length" {
                length = Int(kv[1].trimmingCharacters(in: .whitespaces)) ?? 0
            }
        }
        let bodyStart = headEnd.upperBound
        guard d.count - bodyStart >= length else { return nil }
        return Request(method: String(parts[0]), path: String(parts[1]),
                       body: d[bodyStart..<(bodyStart + length)])
    }

    private func handle(_ r: Request, on c: NWConnection) {
        switch (r.method, r.path) {
        case ("OPTIONS", _):
            respond(c, status: "204 No Content", body: "")
        case ("POST", "/ad"):
            if let report = try? JSONDecoder().decode(BrowserAdReport.self, from: r.body) {
                onReport?(report)
                respond(c, status: "200 OK", body: "{\"ok\":true}")
            } else {
                respond(c, status: "400 Bad Request", body: "{\"ok\":false}")
            }
        case ("GET", "/status"), ("GET", "/"):
            respond(c, status: "200 OK", body: statusJSON?() ?? "{}")
        default:
            respond(c, status: "404 Not Found", body: "{}")
        }
    }

    private func respond(_ c: NWConnection, status: String, body: String) {
        let b = Data(body.utf8)
        let head = "HTTP/1.1 \(status)\r\n" +
            "Content-Type: application/json\r\n" +
            "Content-Length: \(b.count)\r\n" +
            "Access-Control-Allow-Origin: *\r\n" +
            "Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n" +
            "Access-Control-Allow-Headers: Content-Type\r\n" +
            "Access-Control-Allow-Private-Network: true\r\n" +
            "Connection: close\r\n\r\n"
        var out = Data(head.utf8); out.append(b)
        c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
    }
}

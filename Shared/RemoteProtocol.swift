import Foundation

// Gemeinsamer Code für Mac-App und iPhone-Fernbedienung.
//
// Übertragung: TCP im lokalen Netz, der Mac wird per Bonjour gefunden.
// Jede Nachricht ist eine Zeile JSON (abgeschlossen mit "\n").
//   Mac → iPhone: RemoteState (bei jeder Änderung und 4× pro Sekunde für die Pegel)
//   iPhone → Mac: RemoteCommand (nur die Felder, die sich ändern sollen)

enum RemoteProtocol {
    static let serviceType = "_volumizer._tcp"
    static let version = 1
}

enum Preset: String, CaseIterable, Identifiable, Codable {
    case film = "Film"
    case night = "Nacht"
    case dialog = "Nur Dialog"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .film:   return "film"
        case .night:  return "moon.stars"
        case .dialog: return "text.bubble"
        }
    }

    var subtitle: String {
        switch self {
        case .film:   return "Ausgewogen"
        case .night:  return "Leise Nachbarn"
        case .dialog: return "Maximal verständlich"
        }
    }

    var dialogBoost: Double {
        switch self { case .film: return 4; case .night: return 6; case .dialog: return 9 }
    }
    var nightMode: Double {
        switch self { case .film: return 0.5; case .night: return 0.9; case .dialog: return 0.7 }
    }
    var adDuck: Double {
        switch self { case .film: return 6; case .night: return 10; case .dialog: return 6 }
    }

    /// Welche Voreinstellung passt zu diesen Werten? (nil = eigene Einstellung)
    static func matching(dialogBoost: Double, nightMode: Double, adDuck: Double, levelerOn: Bool) -> Preset? {
        guard levelerOn else { return nil }
        return allCases.first {
            abs($0.dialogBoost - dialogBoost) < 0.25 &&
            abs($0.nightMode - nightMode) < 0.02 &&
            abs($0.adDuck - adDuck) < 0.25
        }
    }
}

/// Vollständiger Zustand des Macs.
struct RemoteState: Codable, Equatable {
    var version = RemoteProtocol.version
    var macName = "Mac"
    var isRunning = false
    var processingOn = true
    var dialogBoost = 4.0
    var nightMode = 0.6
    var levelerOn = true
    var adDuck = 6.0
    var outputGain = 0.0
    var systemVolume: Double?            // 0…1, nil wenn das Ausgabegerät keine Lautstärke hat
    var activePreset: Preset?
    var sourceName = ""
    var outputDevice = ""
    var errorMessage: String?
    // Pegel
    var inputDB: Float = -100
    var outputDB: Float = -100
    var compressionDB: Float = 0
    var levelerDB: Float = 0
    var loudSegment = false
}

/// Befehl vom iPhone. Nur gesetzte Felder werden übernommen.
struct RemoteCommand: Codable {
    var running: Bool?
    var processingOn: Bool?
    var preset: Preset?
    var dialogBoost: Double?
    var nightMode: Double?
    var levelerOn: Bool?
    var adDuck: Double?
    var outputGain: Double?
    var systemVolume: Double?
}

/// Zerlegt einen TCP-Datenstrom in einzelne JSON-Zeilen.
struct LineFramer {
    private var buffer = Data()

    mutating func append(_ data: Data) -> [Data] {
        buffer.append(data)
        var lines: [Data] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            if !line.isEmpty { lines.append(Data(line)) }
            buffer.removeSubrange(buffer.startIndex...newline)
        }
        if buffer.count > 1_000_000 { buffer.removeAll() }   // Schutz vor Müll-Daten
        return lines
    }

    static func encode<T: Encodable>(_ value: T) -> Data? {
        guard var data = try? JSONEncoder().encode(value) else { return nil }
        data.append(0x0A)
        return data
    }

    static func decode<T: Decodable>(_ type: T.Type, from line: Data) -> T? {
        try? JSONDecoder().decode(type, from: line)
    }
}

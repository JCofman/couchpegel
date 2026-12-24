/// Voreinstellungen für die beiden Hauptregler.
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

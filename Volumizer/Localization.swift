import Foundation

/// Text in der Sprache des Macs. Schlüssel ist der deutsche Text, Übersetzungen stehen in
/// `en.lproj/Localizable.strings`. `python3 tests/strings.py` prüft, ob welche fehlen.
func L(_ key: String, _ args: CVarArg...) -> String {
    let text = Bundle.main.localizedString(forKey: key, value: key, table: nil)
    return args.isEmpty ? text : String(format: text, arguments: args)
}

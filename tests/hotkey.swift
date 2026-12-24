import AppKit
import Carbon.HIToolbox

/// Tastenkürzel: was erlaubt ist, Speichern und ob das Signal von macOS ankommt. Drückt keine echten Tasten.
@main
struct ShortcutTest {
    @MainActor
    static func main() {
        var failed = false
        func check(_ ok: Bool, _ what: String) {
            print((ok ? "OK     " : "FEHLER ") + what)
            if !ok { failed = true }
        }
        func key(_ code: Int, _ flags: NSEvent.ModifierFlags, _ c: String? = nil) -> KeyShortcut {
            KeyShortcut(keyCode: UInt16(code), flags: flags, character: c)
        }
        check(key(kVK_ANSI_C, [.control, .option, .capsLock], "c").label == "⌃⌥C", "Beschriftung")
        check(key(kVK_ANSI_Minus, [.control, .option], "ß").label == "⌃⌥ß", "Beschriftung ß")
        check(!key(kVK_ANSI_C, .command, "c").isAllowed, "⌘C bleibt frei")
        check(!key(kVK_ANSI_L, .option, "l").isAllowed, "⌥L (@) bleibt frei")
        check(!key(kVK_ANSI_T, [.command, .shift], "t").isAllowed, "⇧⌘T bleibt frei")
        check(key(kVK_F6, .function).isAllowed, "F-Taste allein")

        _ = NSApplication.shared
        let name = "couchpegel-shortcut-test"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }

        let rare = key(kVK_F19, [.control, .option, .shift, .command])
        let first = GlobalShortcut(defaults: defaults)
        var presses = 0
        first.onPress = { presses += 1 }
        first.startRecording()
        first.accept(key(kVK_ANSI_C, .command, "c"))
        check(first.recording && first.problem != nil && first.current == nil, "Unerlaubtes wird erklärt, Aufnahme läuft weiter")
        first.accept(rare)
        check(!first.recording && first.problem == nil && first.current == rare, "Kürzel bei macOS angemeldet")

        var event: EventRef?
        CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &event)
        SendEventToEventTarget(event, GetApplicationEventTarget())
        check(presses == 1, "Signal kommt an")

        first.startRecording()
        first.cancelRecording()
        check(first.current == rare, "Abbrechen behält das Kürzel")
        let data = defaults.data(forKey: "toggleShortcut")
        first.remove()
        check(first.current == nil && defaults.data(forKey: "toggleShortcut") == nil, "Entfernen")
        defaults.set(data, forKey: "toggleShortcut")
        check(GlobalShortcut(defaults: defaults).current == rare, "Nach Neustart noch da")
        if failed { defaults.removePersistentDomain(forName: name); exit(1) }
    }
}

import SwiftUI
import AppKit
import Carbon.HIToolbox

// MARK: - Tastenkürzel für an/aus
//
// Gilt im ganzen System, auch wenn der Film im Vollbild läuft. RegisterEventHotKey braucht dafür
// keine zusätzliche macOS-Erlaubnis: Couchpegel erfährt nur von diesem einen Kürzel, nicht von anderen Tasten.

struct KeyShortcut: Codable, Equatable {
    var keyCode: UInt16
    var modifiers: UInt          // NSEvent.ModifierFlags, nur ⌃ ⌥ ⇧ ⌘
    var key: String              // Beschriftung der Taste

    static let relevant: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }

    init(keyCode: UInt16, flags: NSEvent.ModifierFlags, character: String?) {
        self.keyCode = keyCode
        modifiers = flags.intersection(Self.relevant).rawValue
        if let name = Self.names[Int(keyCode)] {
            key = name
        } else if let c = character?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty {
            key = c.uppercased().count == c.count ? c.uppercased() : c      // sonst würde aus „ß“ „SS“
        } else {
            key = L("Taste %lld", Int(keyCode))
        }
    }

    var label: String {
        (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "")
            + (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "") + key
    }

    /// Das Kürzel fehlt danach in allen anderen Programmen. Darum nur, was dort kaum gebraucht wird:
    /// zwei von ⌃ ⌥ ⌘ oder eine F-Taste. ⌘C oder ⌥L (auf deutschen Tastaturen @) gehen also nicht.
    var isAllowed: Bool {
        if Self.functionKeys[Int(keyCode)] != nil { return true }
        return [.control, .option, .command].filter { flags.contains($0) }.count >= 2
    }

    var carbonModifiers: UInt32 {
        var m = 0
        if flags.contains(.control) { m |= controlKey }
        if flags.contains(.option) { m |= optionKey }
        if flags.contains(.shift) { m |= shiftKey }
        if flags.contains(.command) { m |= cmdKey }
        return UInt32(m)
    }

    private static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7",
        kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14",
        kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20"
    ]
    private static let names: [Int: String] = functionKeys.merging([
        kVK_Space: "␣", kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌤", kVK_Tab: "⇥", kVK_Escape: "⎋",
        kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓"
    ]) { a, _ in a }
}

/// Merkt sich das Kürzel, meldet es bei macOS an und nimmt ein neues auf.
@MainActor
final class GlobalShortcut: ObservableObject {
    @Published private(set) var current: KeyShortcut?
    @Published private(set) var recording = false
    /// Warum das letzte Kürzel nicht ging.
    @Published private(set) var problem: String?
    var onPress: (() -> Void)?

    private let defaults: UserDefaults
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var keyMonitor: Any?
    private var focusObserver: NSObjectProtocol?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: "toggleShortcut"),
           let saved = try? JSONDecoder().decode(KeyShortcut.self, from: data), saved.isAllowed {
            current = saved
            if !register(saved) { problem = L("%@ ist schon vergeben. Nimm ein anderes Kürzel.", saved.label) }
        }
    }

    func startRecording() {
        guard !recording else { return }
        unregister()                    // damit sich auch das bisherige Kürzel noch einmal drücken lässt
        problem = nil
        recording = true
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            MainActor.assumeIsolated { self?.record(e) }
            return nil
        }
        // Menü zu oder anderes Programm vorne: Aufnahme beenden, das alte Kürzel gilt wieder.
        focusObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancelRecording() }
        }
    }

    func cancelRecording() {
        guard recording else { return }
        endRecording()
        problem = nil
        if let current { register(current) }
    }

    func remove() {
        endRecording()
        unregister()
        problem = nil
        current = nil
        defaults.removeObject(forKey: "toggleShortcut")
    }

    private func record(_ e: NSEvent) {
        guard !e.isARepeat else { return }
        let flags = e.modifierFlags.intersection(KeyShortcut.relevant)
        if Int(e.keyCode) == kVK_Escape && flags.isEmpty { return cancelRecording() }
        accept(KeyShortcut(keyCode: e.keyCode, flags: flags, character: e.characters(byApplyingModifiers: [])))
    }

    /// Übernimmt ein aufgenommenes Kürzel. Geht es nicht, läuft die Aufnahme mit Hinweis weiter.
    func accept(_ s: KeyShortcut) {
        guard s.isAllowed else {
            problem = L("%@ brauchen andere Programme. Halte zwei von ⌃ ⌥ ⌘ gedrückt oder nimm eine F-Taste.", s.label)
            return
        }
        guard register(s) else {
            problem = L("%@ ist schon vergeben. Nimm ein anderes Kürzel.", s.label)
            return
        }
        endRecording()
        problem = nil
        current = s
        defaults.set(try? JSONEncoder().encode(s), forKey: "toggleShortcut")
    }

    private func endRecording() {
        recording = false
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let focusObserver { NotificationCenter.default.removeObserver(focusObserver) }
        keyMonitor = nil
        focusObserver = nil
    }

    @discardableResult
    private func register(_ s: KeyShortcut) -> Bool {
        unregister()
        installHandler()
        let id = EventHotKeyID(signature: 0x434F_5543, id: 1)       // "COUC"
        return RegisterEventHotKey(UInt32(s.keyCode), s.carbonModifiers, id,
                                   GetApplicationEventTarget(), 0, &hotKey) == noErr
    }

    private func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
    }

    private func installHandler() {
        guard handler == nil else { return }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        // Das Objekt lebt so lange wie die App, der Zeiger bleibt also gültig.
        InstallEventHandler(GetApplicationEventTarget(), { _, _, me in
            guard let me else { return OSStatus(eventNotHandledErr) }
            let shortcut = Unmanaged<GlobalShortcut>.fromOpaque(me).takeUnretainedValue()
            MainActor.assumeIsolated { shortcut.onPress?() }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }
}

/// Zeile im Menü: Kürzel festlegen, ändern oder entfernen.
struct ShortcutRow: View {
    @ObservedObject var shortcut: GlobalShortcut

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(L("Tastenkürzel für an/aus")).font(.callout)
                Spacer()
                Button(title) { shortcut.recording ? shortcut.cancelRecording() : shortcut.startRecording() }
                    .controlSize(.small)
                    .help(L("Schaltet Couchpegel ein und aus, auch wenn der Film im Vollbild läuft."))
                if shortcut.current != nil && !shortcut.recording {
                    Button { shortcut.remove() } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless).tint(.secondary)
                        .help(L("Tastenkürzel entfernen"))
                        .accessibilityLabel(L("Tastenkürzel entfernen"))
                }
            }
            if let problem = shortcut.problem {
                hint(problem).foregroundStyle(.orange)
            } else if shortcut.recording {
                hint(L("Zum Beispiel ctrl ⌃ und option ⌥ halten und C drücken. Esc bricht ab.")).foregroundStyle(.secondary)
            }
        }
    }

    private var title: String {
        if shortcut.recording { return L("Tasten drücken …") }
        return shortcut.current?.label ?? L("Festlegen …")
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.caption).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Kurze Anzeige

/// Was nach dem Kürzel kurz über dem Film steht. Im Vollbild ist die Menüleiste ja ausgeblendet.
struct ToggleSignView: View {
    enum State { case on, off, failed }
    let state: State

    var text: String {
        switch state {
        case .on: return L("Couchpegel ist an")
        case .off: return L("Couchpegel ist aus")
        case .failed: return L("Couchpegel ging nicht an. Klick auf das Sofa in der Menüleiste.")
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            BrandMark(size: 28).saturation(state == .on ? 1 : 0).opacity(state == .on ? 1 : 0.7)
            Text(text).font(.title3.weight(.medium)).foregroundStyle(.white)
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
        .background(Color.black.opacity(0.78), in: Capsule())
        .fixedSize()
    }
}

/// Fenster für die kurze Anzeige: nimmt keine Klicks und keinen Fokus, liegt auch über Vollbild-Filmen.
@MainActor
final class ToggleSign {
    private var panel: NSPanel?
    private var hideTimer: Timer?

    func show(_ state: ToggleSignView.State) {
        let p = panel ?? makePanel()
        panel = p
        let host = NSHostingView(rootView: ToggleSignView(state: state))
        p.contentView = host
        let size = host.fittingSize
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let area = screen?.visibleFrame else { return }
        p.setFrame(NSRect(x: area.midX - size.width / 2, y: area.maxY - size.height - 48,
                          width: size.width, height: size.height), display: true)
        p.alphaValue = 1
        p.orderFrontRegardless()
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: host.rootView.text, .priority: NSAccessibilityPriorityLevel.high.rawValue])

        hideTimer?.invalidate()
        let t = Timer(timeInterval: state == .failed ? 4 : 1.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.panel?.orderOut(nil) }
        }
        RunLoop.main.add(t, forMode: .common)
        hideTimer = t
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.sharingType = .none
        return p
    }
}

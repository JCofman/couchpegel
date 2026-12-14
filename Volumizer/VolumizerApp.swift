import SwiftUI
import AppKit
import Combine

@main
struct VolumizerApp: App {
    @NSApplicationDelegateAdaptor(StatusBarController.self) private var statusBar

    var body: some Scene {
        Settings { EmptyView() }
    }
}

/// Menüleisten-Symbol mit Popover. Eigene Steuerung statt MenuBarExtra, damit das Menü im
/// Transparent-Modus offen bleiben kann (schließt dann nicht beim Wegklicken).
@MainActor
final class StatusBarController: NSObject, NSApplicationDelegate {
    private var model: AppModel!
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        model = AppModel()

        let host = NSHostingController(rootView: MenuView(model: model))
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        popover.behavior = .transient
        popover.animates = false

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover)
        // Symbol: aus / aktiv / Werbung stumm
        model.$isRunning.combineLatest(model.$meters.map { $0.adMuted > 0.5 }.removeDuplicates())
            .sink { [weak self] running, muted in
                let name = !running ? "speaker.wave.2.circle"
                    : (muted ? "speaker.slash.circle.fill" : "speaker.wave.2.circle.fill")
                self?.statusItem.button?.image = NSImage(
                    systemSymbolName: name,
                    accessibilityDescription: muted ? "Volumizer – Werbung stumm" : "Volumizer")
            }
            .store(in: &cancellables)

        model.onTransparentChange = { [weak self] on in
            // Transparent: bleibt offen, bis man aufs Symbol klickt oder den Modus ausschaltet
            self?.popover.behavior = on ? .applicationDefined : .transient
        }
        if model.transparentMode { model.onTransparentChange?(true) }
        if CommandLine.arguments.contains("--snapshot") || CommandLine.arguments.contains("--transparent") {
            model.debugMode = true
            if !model.transparentMode { model.transparentMode = true }
            DispatchQueue.main.async { self.show() }
        }
    }

    @objc private func togglePopover() {
        popover.isShown ? popover.performClose(nil) : show()
    }

    private func show() {
        guard let button = statusItem.button else { return }
        model.refreshApps()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        NSApp.activate(ignoringOtherApps: true)
    }
}

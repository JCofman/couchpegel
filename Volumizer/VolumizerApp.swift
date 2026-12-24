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
    private var overlay: DebugOverlayController!
    private let sign = ToggleSign()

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
                let icon = Brand.menuBarIcon(!running ? .off : (muted ? .adMuted : .on))
                icon.accessibilityDescription = muted ? L("Couchpegel – Werbung stumm") : "Couchpegel"
                self?.statusItem.button?.image = icon
            }
            .store(in: &cancellables)

        // Tastenkürzel: umschalten und kurz über dem Film zeigen, was jetzt gilt
        model.shortcut.onPress = { [weak self] in
            guard let self else { return }
            let turningOn = !self.model.isRunning
            self.model.toggleRunning()
            self.sign.show(self.model.isRunning ? .on : (turningOn ? .failed : .off))
        }

        // Debug = kleines Overlay über dem Video, das zeigt, was Couchpegel gerade macht
        overlay = DebugOverlayController(model: model)
        model.$debugMode
            .sink { [weak self] on in on ? self?.overlay.show() : self?.overlay.hide() }
            .store(in: &cancellables)
        model.$overlayCorner
            .sink { [weak self] c in self?.overlay.corner = c }
            .store(in: &cancellables)

        model.onTransparentChange = { [weak self] on in
            // Transparent: bleibt offen, bis man aufs Symbol klickt oder den Modus ausschaltet
            self?.popover.behavior = on ? .applicationDefined : .transient
        }
        if model.transparentMode { model.onTransparentChange?(true) }
        // Erster Start: Begrüßung von selbst zeigen und offen lassen, während macOS fragt oder Chrome vorne ist
        model.$welcomeDone
            .sink { [weak self] done in
                guard let self else { return }
                self.popover.behavior = done && !self.model.transparentMode ? .transient : .applicationDefined
            }
            .store(in: &cancellables)
        if !model.welcomeDone { DispatchQueue.main.async { self.show() } }
        if CommandLine.arguments.contains("--snapshot") || CommandLine.arguments.contains("--transparent") {
            model.debugMode = true
            if !model.transparentMode { model.transparentMode = true }
            DispatchQueue.main.async { self.show() }
        }
        // Debug: Overlay als PNG speichern (`--overlay-snapshot /pfad.png`)
        if let i = CommandLine.arguments.firstIndex(of: "--overlay-snapshot"), i + 1 < CommandLine.arguments.count {
            let path = CommandLine.arguments[i + 1]
            model.debugMode = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                guard let self else { return }
                let r = ImageRenderer(content: DebugOverlayView(model: self.model, ads: self.model.ads, events: OverlayEvents())
                    .background(Color.black))
                r.scale = 2
                if let img = r.nsImage, let tiff = img.tiffRepresentation,
                   let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: path))
                }
            }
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

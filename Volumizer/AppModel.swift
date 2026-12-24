import Foundation
import SwiftUI
import AppKit

@MainActor
final class AppModel: ObservableObject {
    private let engine = AudioEngine()
    private let defaults = UserDefaults.standard

    // Status
    @Published private(set) var isRunning = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var outputDevice = ""
    @Published private(set) var apps: [AudioApp] = []
    @Published var selectedSourceID: String = "system" {
        didSet {
            frames.setSource(bundleID: selectedSourceID == "system" ? nil : selectedSourceID)
            if isRunning { restart() }
        }
    }

    // Regler (werden gespeichert)
    @Published var processingOn: Bool { didSet { push() } }
    @Published var dialogBoost: Double { didSet { push() } }
    @Published var nightMode: Double { didSet { push() } }
    @Published var levelerOn: Bool { didSet { push() } }
    @Published var adDuck: Double { didSet { push() } }
    @Published var outputGain: Double { didSet { push() } }
    @Published var sceneDetection: Bool { didSet { push() } }
    /// Kernfunktion: Werbung stumm schalten und danach wieder einschalten.
    @Published var adMute: Bool { didSet { push() } }
    /// Debug/Experimente (laya, Transparent-Modus, Feinregler). Aus = schlankes Menü.
    @Published var debugMode: Bool {
        didSet {
            defaults.set(debugMode, forKey: "debugMode")
            if !debugMode { transparentMode = false; processingOn = true }
        }
    }
    /// Debug-Overlay: Ecke des Bildschirms.
    @Published var overlayCorner: OverlayCorner = OverlayCorner(rawValue: UserDefaults.standard.string(forKey: "overlayCorner") ?? "") ?? .topRight {
        didSet { defaults.set(overlayCorner.rawValue, forKey: "overlayCorner") }
    }
    /// Werbung ist gerade erkannt und der Ton stumm.
    var adMutedNow: Bool { isRunning && meters.adMuted > 0.5 }

    /// Tastenkürzel für an/aus (Shortcut.swift)
    let shortcut = GlobalShortcut()

    /// Erster Start abgeschlossen (WelcomeView).
    @Published var welcomeDone: Bool { didSet { defaults.set(welcomeDone, forKey: "welcomeDone") } }

    func openAudioSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Was der Nutzer tun muss (wird oben im Menü gezeigt)

    /// Bild-Check ist an, aber macOS erlaubt keine Bildschirmaufnahme.
    var screenCaptureMissing: Bool { layaOn && layaUnavailable == nil && !CGPreflightScreenCaptureAccess() }
    /// Werbung soll stumm, aber die Chrome-Erweiterung meldet sich nicht.
    var extensionMissing: Bool { isRunning && adMute && browserAdOn && browserServerUp && liveBrowserTabs.isEmpty }

    /// Erlaubnis anstoßen (trägt Volumizer in die Liste ein) und die passende Systemeinstellung öffnen.
    func openScreenCaptureSettings() {
        frames.mayAsk = true
        _ = CGRequestScreenCaptureAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    /// macOS übernimmt die Bildschirm-Erlaubnis erst nach einem Neustart der App.
    func relaunch() {
        let path = Bundle.main.bundleURL.path
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", path]
        try? p.run()
        let wasRunning = isRunning
        stop()
        defaults.set(wasRunning, forKey: "runningOn")     // nach dem Neustart gleich weiterlaufen
        NSApp.terminate(nil)
    }

    /// Ordner der Chrome-Erweiterung: im Projekt der Ordner selbst, sonst eine Kopie aus der App.
    /// Chrome kann keinen Ordner innerhalb einer App auswählen, darum liegt sie sichtbar in ~/Applications.
    var browserExtensionFolder: URL? {
        let build = Bundle.main.bundleURL.deletingLastPathComponent()
        let project = build.deletingLastPathComponent().appendingPathComponent("browser-extension")
        if build.lastPathComponent == "build", FileManager.default.fileExists(atPath: project.path) { return project }
        return Self.bundledExtension == nil ? nil : Self.extensionCopy
    }

    private static let extensionCopy = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Applications/Couchpegel Chrome Extension")
    private static var bundledExtension: URL? {
        Bundle.main.url(forResource: "browser-extension", withExtension: nil)
    }

    /// Kopiert die Erweiterung aus der App, wenn sie fehlt oder zu einer anderen Version gehört.
    private func updateExtensionCopy() {
        guard let source = Self.bundledExtension else { return }
        let fm = FileManager.default, copy = Self.extensionCopy
        let manifest = { (u: URL) in try? Data(contentsOf: u.appendingPathComponent("manifest.json")) }
        if fm.fileExists(atPath: copy.path), manifest(copy) == manifest(source) { return }
        try? fm.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: copy)
        try? fm.copyItem(at: source, to: copy)
    }

    func showBrowserExtensionFolder() {
        guard let url = browserExtensionFolder else { return }
        if url == Self.extensionCopy { updateExtensionCopy() }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // laya-Experiment (nur Anzeige)
    @Published var layaOn: Bool { didSet { defaults.set(layaOn, forKey: "layaOn"); updateLaya() } }
    @Published private(set) var layaStatus = ""
    @Published private(set) var layaResult: LayaResult?
    @Published private(set) var layaFrame = LayaFrameInfo()
    /// Warum der Bild-Check auf diesem Mac nicht geht (nil = geht).
    @Published private(set) var layaUnavailable: String?
    /// Warum er gerade pausiert, obwohl er eingeschaltet ist (nil = läuft).
    @Published private(set) var layaPaused: String?
    private var layaRunning = false
    private var memoryTight = false
    private let memoryPressure = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
    private let laya = LayaClient()
    private let frames = FrameGrabber()

    // Browser-Erweiterung: meldet Werbung auf YouTube / Prime Video / Netflix
    @Published var browserAdOn: Bool { didSet { defaults.set(browserAdOn, forKey: "browserAdOn"); updateBrowserAd() } }
    @Published var browserAdDuck: Double { didSet { defaults.set(browserAdDuck, forKey: "browserAdDuck"); pushBrowserAd() } }
    @Published private(set) var browserTabs: [BrowserTabState] = []
    @Published private(set) var browserServerUp = false
    private let browserServer = BrowserAdServer()
    private var browserTimer: Timer?
    /// Tabs gelten als weg, wenn 6 s kein Lebenszeichen kam.
    var liveBrowserTabs: [BrowserTabState] { browserTabs.filter { Date().timeIntervalSince($0.lastSeen) < 6 } }
    var browserAdActive: Bool { browserAdOn && liveBrowserTabs.contains { $0.ad } }
    /// „Keine Werbung“ gedrückt: Browser-Signal ignorieren, bis es von selbst endet.
    private var browserAdRejected = false
    var browserAdSummary: String {
        guard browserAdOn else { return L("aus") }
        guard browserServerUp else { return L("Server startet …") }
        let live = liveBrowserTabs
        if let t = live.first(where: \.ad) { return "\(t.site): \(t.reason)" }
        if live.isEmpty { return L("keine Erweiterung verbunden") }
        return L("%@ – kein Ad", live.map(\.site).joined(separator: ", "))
    }

    /// Transparent-Modus (Debug): Menü bleibt offen und zeigt Original und Angepasst nebeneinander.
    /// Der Ton bleibt dabei bearbeitet (A/B wird ausgeblendet).
    @Published var transparentMode = false {
        didSet {
            guard transparentMode != oldValue else { return }
            if transparentMode {
                processingOn = true
                transparent.start()
            } else {
                transparent.stop()
            }
            defaults.set(transparentMode, forKey: "transparentMode")
            onTransparentChange?(transparentMode)
        }
    }
    lazy var transparent = TransparentModel(ring: engine.shared.meterRing)
    /// Werbe-Erkennung: Wiederholung (Fingerabdruck), Pause vor Werbung, Medien-Infos (AdDetector.swift)
    lazy var ads = AdDetectionModel(shared: engine.shared)
    /// Die Menüleisten-Steuerung hält das Menü offen, solange der Modus an ist.
    var onTransparentChange: ((Bool) -> Void)?
    var targetDB: Double { Double(engine.shared.params.pointee.targetDB) }

    var activePreset: Preset? {
        Preset.matching(dialogBoost: dialogBoost, nightMode: nightMode, adDuck: adDuck, levelerOn: levelerOn)
    }

    // Pegelanzeige
    @Published private(set) var meters = DSPMeters()
    private var meterTimer: Timer?

    init() {
        let d = UserDefaults.standard
        d.register(defaults: [
            "processingOn": true, "dialogBoost": 4.0, "nightMode": 0.5,
            "levelerOn": true, "adDuck": 6.0, "outputGain": 0.0,
            "sceneDetection": true, "layaOn": false,
            "browserAdOn": true, "browserAdDuck": 15.0,
            "adMute": true, "debugMode": false
        ])
        processingOn = d.bool(forKey: "processingOn")
        dialogBoost = d.double(forKey: "dialogBoost")
        nightMode = d.double(forKey: "nightMode")
        levelerOn = d.bool(forKey: "levelerOn")
        adDuck = d.double(forKey: "adDuck")
        outputGain = d.double(forKey: "outputGain")
        sceneDetection = d.bool(forKey: "sceneDetection")
        adMute = d.bool(forKey: "adMute")
        debugMode = d.bool(forKey: "debugMode")
        // Bild-Check (laya) nur auf Wunsch: einmalig für alle ausschalten, die ihn über die alte Vorgabe anhatten.
        if !d.bool(forKey: "layaOptInV1") {
            d.set(true, forKey: "layaOptInV1")
            d.set(false, forKey: "layaOn")
        }
        layaOn = d.bool(forKey: "layaOn")
        // Wer Volumizer schon einmal benutzt hat, braucht keine Begrüßung.
        welcomeDone = d.bool(forKey: "welcomeDone") || d.object(forKey: "runningOn") != nil
        browserAdOn = d.bool(forKey: "browserAdOn")
        browserAdDuck = d.double(forKey: "browserAdDuck")
        push()
        setUpLaya()
        setUpBrowserAd()
        _ = ads
        // Nach einem Update die schon benutzte Kopie der Erweiterung mitziehen
        if browserExtensionFolder == Self.extensionCopy, FileManager.default.fileExists(atPath: Self.extensionCopy.path) {
            updateExtensionCopy()
        }

        engine.onStateChange = { [weak self] error in
            Task { @MainActor in self?.engineChanged(error) }
        }
        refreshApps()

        // War Volumizer beim letzten Beenden an, läuft es nach einem Neustart gleich weiter.
        // Debug-Startoptionen: `open build/Couchpegel.app --args --autostart --snapshot /tmp/t.png`
        if d.bool(forKey: "runningOn") || CommandLine.arguments.contains("--autostart") {
            DispatchQueue.main.async { [weak self] in self?.start() }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
            let path = CommandLine.arguments[i + 1]
            debugMode = true
            transparentMode = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.snapshotTransparent(to: path) }
        }
    }

    // MARK: Steuerung

    func toggleRunning() {
        isRunning ? stop() : start()
    }

    func start() {
        do {
            try engine.start(source: currentSource())
            isRunning = true
            defaults.set(true, forKey: "runningOn")
            errorMessage = nil
            outputDevice = engine.outputDeviceName
            startMeters()
            ads.engineDidChange(running: true)
            layaSoon()
        } catch {
            isRunning = false
            errorMessage = error.localizedDescription
        }
    }

    func stop() {
        engine.stop()
        isRunning = false
        defaults.set(false, forKey: "runningOn")
        meterTimer?.invalidate()
        meterTimer = nil
        meters = DSPMeters()
        ads.engineDidChange(running: false)
        layaSoon()
    }

    /// Erst nach dem aktuellen Durchlauf, damit ein Quellenwechsel (aus + an) laya nicht neu lädt.
    private func layaSoon() {
        DispatchQueue.main.async { [weak self] in self?.updateLaya() }
    }

    func refreshApps() {
        apps = AudioProcessList.current()
    }

    func apply(_ preset: Preset) {
        processingOn = true
        levelerOn = true
        dialogBoost = preset.dialogBoost
        nightMode = preset.nightMode
        adDuck = preset.adDuck
    }

    /// Debug: Transparent-Anzeige als PNG speichern (ohne Bildschirmaufnahme-Berechtigung).
    func snapshotTransparent(to path: String) {
        let r = ImageRenderer(content: VStack(alignment: .leading, spacing: 8) {
                TransparentPanel(app: self, model: transparent)
                AdDetectionPanel(ads: ads, running: isRunning, levelerOn: levelerOn)
            }
            .frame(width: 528).padding(16).background(Color(nsColor: .windowBackgroundColor)))
        r.scale = 2
        guard let img = r.nsImage, let tiff = img.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: URL(fileURLWithPath: path))
    }

    // MARK: laya-Experiment

    private func setUpLaya() {
        laya.onStatus = { [weak self] s in MainActor.assumeIsolated { self?.layaStatus = s } }
        laya.onResult = { [weak self] r in MainActor.assumeIsolated { self?.layaResult = r } }
        laya.onFrameInfo = { [weak self] f in MainActor.assumeIsolated { self?.layaFrame = f } }
        let shared = engine.shared
        laya.sounds = { shared.scene.pointee }
        let client = laya
        frames.onFrame = { frame in client.handle(frame: frame) }
        // Wird der Speicher knapp, macht laya Platz und kommt danach von selbst wieder.
        memoryPressure.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.memoryTight = self.memoryPressure.data != .normal
                self.updateLaya()
            }
        }
        memoryPressure.activate()
        updateLaya()
    }

    /// laya schaut nur aufs Standbild (kein Ton, kein Whisper) und nur, wenn sich am Bild etwas tut.
    /// Läuft nur, wenn eingeschaltet, Volumizer an ist und der Mac genug Reserven hat.
    private func updateLaya() {
        layaUnavailable = LayaResources.unavailableReason()
        layaPaused = nil
        if layaOn && isRunning && layaUnavailable == nil {
            if memoryTight || (!layaRunning && LayaResources.freeGB < LayaResources.minFreeGB) {
                layaPaused = L("Pausiert – gerade zu wenig freier Arbeitsspeicher")
            }
        }
        if layaOn && isRunning && layaUnavailable == nil && layaPaused == nil {
            layaRunning = true
            laya.start()
            frames.start()
        } else {
            layaRunning = false
            laya.stop()
            frames.stop()
            layaStatus = ""
            layaResult = nil
            layaFrame = LayaFrameInfo()
        }
    }

    // MARK: Browser-Erweiterung

    private func setUpBrowserAd() {
        browserServer.onReport = { [weak self] r in MainActor.assumeIsolated { self?.receive(r) } }
        browserServer.statusJSON = { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return "{}" }
                let tabs = self.liveBrowserTabs.map {
                    "{\"tab\":\"\($0.tab)\",\"site\":\"\($0.site)\",\"ad\":\($0.ad)}"
                }.joined(separator: ",")
                return "{\"enabled\":\(self.browserAdOn),\"adActive\":\(self.browserAdActive),\"duckDB\":\(self.browserAdDuck),\"tabs\":[\(tabs)]}"
            }
        }
        updateBrowserAd()
    }

    private func updateBrowserAd() {
        if browserAdOn {
            browserServer.start()
            if browserTimer == nil {
                let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                    Task { @MainActor in self?.browserTick() }
                }
                RunLoop.main.add(t, forMode: .common)
                browserTimer = t
            }
        } else {
            browserServer.stop()
            browserTimer?.invalidate(); browserTimer = nil
            browserTabs = []
            browserServerUp = false
        }
        pushBrowserAd()
    }

    private func receive(_ r: BrowserAdReport) {
        guard browserAdOn else { return }
        let now = Date()
        if let i = browserTabs.firstIndex(where: { $0.tab == r.tab }) {
            let was = browserTabs[i].ad
            browserTabs[i].site = r.site
            browserTabs[i].ad = r.ad
            browserTabs[i].reason = r.reason ?? ""
            browserTabs[i].lastSeen = now
            if r.ad && !was { browserTabs[i].adSince = now }
            if !r.ad { browserTabs[i].adSince = nil }
        } else {
            browserTabs.append(BrowserTabState(tab: r.tab, site: r.site, ad: r.ad, reason: r.reason ?? "",
                                               lastSeen: now, adSince: r.ad ? now : nil))
        }
        if let i = browserTabs.firstIndex(where: { $0.tab == r.tab }) {
            browserTabs[i].noAdCertain = !r.ad && r.playing == true && r.trusted == true
        }
        pushBrowserAd()
    }

    /// Fehlalarm: sofort wieder Ton, und diesen Abschnitt künftig nicht mehr stumm schalten.
    func rejectAd() {
        browserAdRejected = browserAdActive
        ads.rejectCurrent()
        DecisionLog.write("Nutzer: keine Werbung")
        pushBrowserAd()
    }

    private func browserTick() {
        browserServerUp = browserServer.listening
        browserTabs.removeAll { Date().timeIntervalSince($0.lastSeen) > 30 }
        pushBrowserAd()
    }

    private func pushBrowserAd() {
        let p = engine.shared.params
        if !browserAdActive { browserAdRejected = false }
        p.pointee.browserAd = browserAdActive && !browserAdRejected ? 1 : 0
        p.pointee.browserNoAd = browserAdOn && !browserAdActive && liveBrowserTabs.contains { $0.noAdCertain } ? 1 : 0
        p.pointee.browserAdDuckDB = Float(browserAdDuck)
        objectWillChange.send()
    }

    // MARK: Intern

    private func currentSource() throws -> AudioSource {
        guard selectedSourceID != "system" else { return .wholeSystem }
        refreshApps()                                    // Prozess-IDs ändern sich (z. B. neuer Tab)
        guard let app = apps.first(where: { $0.id == selectedSourceID }) else {
            throw VolumizerError(L("Die gewählte App spielt gerade keinen Ton. Starte erst das Video, dann Couchpegel."))
        }
        return .app(app)
    }

    private func restart() {
        stop()
        start()
    }

    private func engineChanged(_ error: Error?) {
        if let error {
            stop()
            errorMessage = error.localizedDescription
        } else {
            outputDevice = engine.outputDeviceName
        }
    }

    private func push() {
        let p = engine.shared.params
        p.pointee.processingOn = processingOn ? 1 : 0
        p.pointee.dialogBoostDB = Float(dialogBoost)
        p.pointee.nightMode = Float(nightMode)
        p.pointee.levelerOn = levelerOn ? 1 : 0
        p.pointee.adDuckDB = Float(adDuck)
        p.pointee.outputGainDB = Float(outputGain)
        p.pointee.sceneOn = sceneDetection ? 1 : 0
        p.pointee.adMuteOn = adMute ? 1 : 0

        defaults.set(processingOn, forKey: "processingOn")
        defaults.set(dialogBoost, forKey: "dialogBoost")
        defaults.set(nightMode, forKey: "nightMode")
        defaults.set(levelerOn, forKey: "levelerOn")
        defaults.set(adDuck, forKey: "adDuck")
        defaults.set(outputGain, forKey: "outputGain")
        defaults.set(sceneDetection, forKey: "sceneDetection")
        defaults.set(adMute, forKey: "adMute")
    }

    /// Nur Zeit, Quelle und Werte – keine Titel. Damit sich ein Filmabend hinterher nachvollziehen lässt.
    private func logMute() {
        let s = ads.status
        let p = engine.shared.params.pointee
        DecisionLog.write(String(format: "%@ · Browser %.0f · Wert %.2f · Wiederholung %.2f · Pause %.2f · Medien %.2f",
                                 meters.adMuted > 0.5 ? "stumm" : "wieder an", p.browserAd, p.adScore,
                                 s.repeatScore, s.breakScore, s.nowPlayingScore))
    }

    private func startMeters() {
        meterTimer?.invalidate()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let wasMuted = self.meters.adMuted > 0.5
                self.meters = self.engine.shared.meters.pointee
                if wasMuted != (self.meters.adMuted > 0.5) { self.logMute() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)       // läuft auch, während das Menü offen ist
        meterTimer = timer
    }
}

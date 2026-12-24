import SwiftUI
import AppKit

/// Höhe des Menüinhalts. Kein @State: dessen Makro fehlt in den Command Line Tools.
final class MenuSize: ObservableObject {
    @Published var height: CGFloat = 500
}

struct MenuView: View {
    @ObservedObject var model: AppModel
    @StateObject private var size = MenuSize()

    var body: some View {
        // Höher als der Bildschirm? Dann scrollen, sonst schneidet macOS den Kopf mit dem Schalter ab.
        ScrollView(.vertical) {
            Group {
                if model.welcomeDone { menu } else { WelcomeView(model: model) }
            }
            .padding(16)
            .frame(width: width)
            .background(GeometryReader { g in
                Color.clear
                    .onAppear { size.height = g.size.height }
                    .onChange(of: g.size.height) { _, h in size.height = h }
            })
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: width, height: min(size.height, maxHeight))
        .tint(Brand.accent)
    }

    private var width: CGFloat { model.transparentMode ? 560 : 340 }
    private var maxHeight: CGFloat { max(300, (NSScreen.main?.visibleFrame.height ?? 800) - 24) }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            attention
            sourcePicker
            Divider()
            modePicker
            controls
            Divider()
            nowSection
            Divider()
            ShortcutRow(shortcut: model.shortcut)
            if model.debugMode {
                Divider()
                debugControls
            }
            Divider()
            footer
        }
    }

    // MARK: Kopf

    private var header: some View {
        HStack(spacing: 10) {
            BrandMark()
            VStack(alignment: .leading, spacing: 2) {
                Text("Couchpegel").font(.headline)
                Text(statusText)
                    .font(.caption).foregroundStyle(model.adMutedNow ? Color.pink : Color.secondary)
            }
            Spacer()
            Toggle("", isOn: Binding(get: { model.isRunning }, set: { _ in model.toggleRunning() }))
                .toggleStyle(.switch)
                .labelsHidden()
                .help(L("Couchpegel ein- oder ausschalten"))
        }
    }

    private var statusText: String {
        guard model.isRunning else { return L("Aus – du hörst den Originalton") }
        if model.adMutedNow { return L("Werbung stumm – gleich geht’s weiter") }
        if !model.processingOn { return L("Vergleich: du hörst gerade den Originalton") }
        return L("An – lehn dich zurück")
    }

    // MARK: Was du tun musst

    @ViewBuilder
    private var attention: some View {
        if let error = model.errorMessage {
            NoticeBox(icon: "exclamationmark.triangle.fill", color: .red, text: error)
        }
        if model.screenCaptureMissing {
            NoticeBox(icon: "rectangle.dashed.badge.record", color: .orange,
                      text: L("Für den Bild-Check braucht Couchpegel die Erlaubnis „Bildschirmaufnahme“. Einschalten, dann Couchpegel neu starten. Schon eingeschaltet? Dann den Eintrag mit „−“ entfernen und neu erlauben.")) {
                Button(L("Einstellungen öffnen")) { model.openScreenCaptureSettings() }
                Button(L("Neu starten")) { model.relaunch() }
            }
        }
        if model.extensionMissing {
            NoticeBox(icon: "puzzlepiece.extension", color: .orange,
                      text: L("Chrome-Erweiterung nicht verbunden. Ohne sie wird neue Werbung meist nicht erkannt. In Chrome unter chrome://extensions den Entwicklermodus an, „Entpackte Erweiterung laden“ und diesen Ordner wählen, dann den Film-Tab neu laden.")) {
                if model.browserExtensionFolder != nil {
                    Button(L("Ordner zeigen")) { model.showBrowserExtensionFolder() }
                }
            }
        }
    }

    // MARK: Quelle & Modus

    private var sourcePicker: some View {
        HStack {
            Picker(L("Quelle"), selection: $model.selectedSourceID) {
                Text(L("Gesamter Mac-Ton")).tag("system")
                if !model.apps.isEmpty { Divider() }
                ForEach(model.apps) { app in
                    Text(app.isPlaying ? "\(app.name)  ♪" : app.name).tag(app.id)
                }
            }
            .tint(.primary)
            .help(L("Welcher Ton bearbeitet wird. „Gesamter Mac-Ton“ funktioniert immer."))
            Button { model.refreshApps() } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless).tint(.secondary)
                .help(L("App-Liste aktualisieren"))
        }
    }

    /// Ein Modus = eine Vorgabe für die beiden Regler darunter. Welcher aktiv ist, sieht man sofort.
    private var modePicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker(L("Modus"), selection: Binding(
                get: { model.activePreset },
                set: { if let p = $0 { model.apply(p) } })) {
                ForEach(Preset.allCases) { preset in
                    Text(L(preset.rawValue)).tag(Optional(preset))
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden().controlSize(.small)     // sonst ragt die Auswahl auf Englisch über den Menürand
            Text(modeText)
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var modeText: String {
        switch model.activePreset {
        case .film: return L("Film: ausgewogen für normale Lautstärke.")
        case .night: return L("Nacht: Action stark gedämpft, Dialoge deutlich lauter – für leise Abende.")
        case .dialog: return L("Nur Dialog: Stimmen so verständlich wie möglich.")
        case nil: return L("Eigene Einstellung – tippe oben einen Modus an, um zurückzusetzen.")
        }
    }

    /// Die Kernfunktionen – mehr braucht es für einen entspannten Filmabend nicht.
    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            slider(L("Action leiser"), value: $model.nightMode, range: 0...1,
                   text: strength(model.nightMode))
            slider(L("Dialoge lauter"), value: $model.dialogBoost, range: 0...10,
                   text: strength(model.dialogBoost / 10))
            Toggle(L("Werbung stumm schalten"), isOn: $model.adMute)
                .help(L("Bei Werbung wird der Ton stumm geschaltet und danach automatisch wieder eingeschaltet."))
            if !model.adMute {
                Text(L("Werbung wird dann nur leiser gemacht."))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func strength(_ v: Double) -> String {
        switch v {
        case ..<0.05: return L("aus")
        case ..<0.35: return L("leicht")
        case ..<0.7: return L("mittel")
        default: return L("stark")
        }
    }

    // MARK: Jetzt gerade

    @ViewBuilder
    private var nowSection: some View {
        if model.transparentMode {
            VStack(alignment: .leading, spacing: 6) {
                TransparentPanel(app: model, model: model.transparent)
                debugReadouts
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("Jetzt gerade")).font(.caption.bold()).foregroundStyle(.secondary)
                if !model.isRunning {
                    Text(L("Couchpegel ist aus. Oben rechts einschalten."))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    MeterRow(title: L("Ton"), db: model.meters.outputDB)
                    if model.adMutedNow {
                        Label(L("Werbung erkannt – stumm, kommt danach von selbst zurück"),
                              systemImage: "speaker.slash.fill")
                            .font(.caption).foregroundStyle(.pink)
                        Button(L("Ist keine Werbung – Ton an")) { model.rejectAd() }
                            .controlSize(.small)
                            .help(L("Fehlalarm: Ton sofort wieder an, dieser Abschnitt wird nicht mehr stumm geschaltet"))
                    } else if model.sceneDetection {
                        SceneRow(meters: model.meters, showNumbers: model.debugMode)
                    }
                    if model.layaOn && model.layaUnavailable == nil && model.layaPaused == nil && !model.screenCaptureMissing {
                        PictureCheckRow(status: model.layaStatus, result: model.layaResult, frame: model.layaFrame)
                    }
                }
            }
        }
    }

    /// Rohwerte für die Fehlersuche, nur im Debug-Modus.
    @ViewBuilder
    private var debugReadouts: some View {
        Text(L("Messwerte")).font(.caption.bold()).foregroundStyle(.secondary).padding(.top, 4)
        if !model.transparentMode {
            MeterRow(title: L("Original"), db: model.meters.inputDB)
            MeterRow(title: L("Bearbeitet"), db: model.meters.outputDB)
            HStack {
                Text(L("Regelung")).font(.caption).frame(width: 64, alignment: .leading)
                Text(String(format: L("Spitzen −%.0f dB · Angleichen %+.0f dB"),
                            model.meters.compressionDB, model.meters.levelerDB))
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        if model.layaOn {
            LayaRow(status: model.layaStatus, result: model.layaResult, frame: model.layaFrame)
        }
        if model.browserAdOn { BrowserRow(model: model) }
        AdDetectionSummary(ads: model.ads)
        if model.transparentMode {
            AdDetectionPanel(ads: model.ads, running: model.isRunning, levelerOn: model.levelerOn)
        }
        if model.meters.loudSegment > 0.5 {
            Label(L("Plötzlich lauter Abschnitt – wird abgesenkt"),
                  systemImage: "speaker.badge.exclamationmark")
                .font(.caption).foregroundStyle(.orange)
        }
    }

    // MARK: Debug

    private var debugControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Debug & Feinregler")).font(.caption.bold()).foregroundStyle(.secondary)
            HStack {
                Label(L("Overlay über dem Video zeigt, was passiert"), systemImage: "rectangle.inset.topright.filled")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: $model.overlayCorner) {
                    ForEach(OverlayCorner.allCases) { Text(L($0.rawValue)).tag($0) }
                }
                .labelsHidden().controlSize(.small).fixedSize()
                .help(L("Ecke des Bildschirms für das Overlay"))
            }

            Toggle(L("Originalton zum Vergleich"), isOn: Binding(
                get: { !model.processingOn }, set: { model.processingOn = !$0 }))
                .disabled(model.transparentMode)
                .help(L("An = Couchpegel bearbeitet kurz nichts, du hörst das Original. Wieder aus = bearbeitet."))

            group(L("Erkennung"))
            Toggle(L("Stimmen, Musik und Action am Ton erkennen"), isOn: $model.sceneDetection)
                .help(L("Ohne diese Erkennung wirken „Action leiser“ und „Dialoge lauter“ pauschal auf alles."))
            Toggle(L("Werbe-Signal von der Chrome-Erweiterung"), isOn: $model.browserAdOn)
            if model.browserAdOn && !model.adMute {
                slider(L("Werbung im Browser leiser um"), value: $model.browserAdDuck, range: 0...30,
                       text: String(format: "%.0f dB", model.browserAdDuck))
            }
            AdMasterToggle(ads: model.ads)
            Toggle(L("Werbung auch am Bild erkennen (Test)"), isOn: $model.layaOn)
                .disabled(model.layaUnavailable != nil && !model.layaOn)
                .help(L("laya schaut sich alle paar Sekunden das Bild an und sagt, ob es nach Werbung aussieht. Im Moment wird das nur angezeigt und schaltet noch nichts stumm. Braucht die Erlaubnis „Bildschirmaufnahme“."))
            Text(model.layaUnavailable ?? model.layaPaused ?? L("Braucht rund 2 GB Arbeitsspeicher."))
                .font(.caption2).foregroundStyle(.secondary)

            group(L("Lautstärke"))
            Toggle(L("Lautstärke über längere Zeit angleichen"), isOn: $model.levelerOn)
                .help(L("Gleicht über Sekunden aus (leise Szenen lauter, laute leiser). „Action leiser“ fängt dagegen kurze Knaller sofort ab."))
            if model.levelerOn {
                slider(L("Plötzlich laute Abschnitte zusätzlich leiser"), value: $model.adDuck, range: 0...15,
                       text: String(format: "%.0f dB", model.adDuck))
            }
            slider(L("Gesamtlautstärke"), value: $model.outputGain, range: -12...6,
                   text: String(format: "%+.0f dB", model.outputGain))

            group(L("Anzeige"))
            Toggle(isOn: $model.transparentMode) {
                Label(L("Live-Anzeige: Original und bearbeitet"), systemImage: "waveform.path.ecg.rectangle")
            }
            .help(L("Menü bleibt offen und zeigt beide Signale nebeneinander"))
        }
    }

    private func group(_ title: String) -> some View {
        Text(title).font(.caption2).foregroundStyle(.tertiary).padding(.top, 2)
    }

    // MARK: Fuß

    private var footer: some View {
        HStack {
            if model.isRunning, !model.outputDevice.isEmpty {
                Label(model.outputDevice, systemImage: "hifispeaker")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Toggle(isOn: $model.debugMode) {
                Label("Debug", systemImage: "ladybug")
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .tint(.secondary)
            .help(L("Overlay über dem Video und Feinregler einblenden"))
            Button(L("Beenden")) { model.stop(); NSApp.terminate(nil) }
                .buttonStyle(.borderless).tint(.secondary)
        }
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(text).monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.callout)
            Slider(value: value, in: range)
                .controlSize(.small)
        }
    }
}

/// Hinweis, der etwas vom Nutzer braucht – farbig hinterlegt, mit Knöpfen.
struct NoticeBox<Actions: View>: View {
    let icon: String
    let color: Color
    let text: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(text).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: icon).foregroundStyle(color)
            }
            .font(.caption)
            HStack { actions }.controlSize(.small)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }
}

extension NoticeBox where Actions == EmptyView {
    init(icon: String, color: Color, text: String) {
        self.init(icon: icon, color: color, text: text) { EmptyView() }
    }
}

/// laya-Ergebnis in Alltagssprache.
struct PictureCheckRow: View {
    let status: String
    let result: LayaResult?
    let frame: LayaFrameInfo

    private var line: (String, Color) {
        switch frame.state {
        case "schwarz": return (L("Pausiert – der Film ist kopiergeschützt, das Bild ist schwarz"), .secondary)
        case "fehlt": return (L("Kein Film-Fenster zu sehen"), .secondary)
        default: break
        }
        if let r = result {
            if r.choice == "werbung" {
                return (L("Sieht nach Werbung aus (%lld %%) – schaltet noch nichts", Int(r.adProbability * 100)), frame.adSure ? .orange : .yellow)
            }
            return (L("Sieht nach Film aus"), .secondary)
        }
        if status.hasPrefix("Fehler") || status.contains("fehlgeschlagen") || status.contains("beendet") {
            return (L("Funktioniert gerade nicht – Details unter Debug"), .orange)
        }
        return (L("Startet …"), .secondary)
    }

    var body: some View {
        let (text, color) = line
        HStack(alignment: .firstTextBaseline) {
            Text(L("Bild")).font(.caption).frame(width: 64, alignment: .leading)
            Text(text).font(.caption).foregroundStyle(color).lineLimit(2)
            Spacer()
        }
    }
}

struct SceneRow: View {
    let meters: DSPMeters
    var showNumbers = true

    private var label: (String, String, Color) {
        guard meters.sceneActive > 0.5 else { return (L("Hört zu …"), "waveform", .secondary) }
        if meters.sceneAction > 0.35 { return (L("Action – wird leiser gemacht"), "burst", .orange) }
        if meters.sceneSpeech > 0.4 && meters.sceneSpeech >= meters.sceneMusic {
            return (L("Dialog – Stimmen werden lauter"), "person.wave.2", Brand.accent)
        }
        if meters.sceneMusic > 0.4 { return (L("Musik"), "music.note", .purple) }
        return (L("Ruhige Szene / Geräusche"), "waveform", .secondary)
    }

    var body: some View {
        let (text, icon, color) = label
        HStack {
            Text(L("Szene")).font(.caption).frame(width: 64, alignment: .leading)
            Label(text, systemImage: icon).font(.caption).foregroundStyle(color)
            Spacer()
            if showNumbers {
            Text(String(format: L("Sprache %.0f · Musik %.0f · Action %.0f"),
                        meters.sceneSpeech * 100, meters.sceneMusic * 100, meters.sceneAction * 100))
                .font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
                .help(L("Erkennungssicherheit in %"))
            }
        }
    }
}

struct LayaRow: View {
    let status: String
    let result: LayaResult?
    let frame: LayaFrameInfo

    private var frameText: String? {
        switch frame.state {
        case "schwarz": return L("Bild schwarz (DRM-Film) – laya pausiert")
        case "keine Erlaubnis": return L("Bildschirmaufnahme nicht erlaubt – in den Systemeinstellungen erlauben, dann Couchpegel neu starten")
        case "fehlt": return L("Kein Fenster der Quelle sichtbar")
        default: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(L("laya roh")).font(.caption).frame(width: 64, alignment: .leading)
                if let r = result {
                    let ad = r.choice == "werbung"
                    Text(L(ad ? "Werbung %lld %%" : "Film (Werbung %lld %%)", Int(r.adProbability * 100)))
                        .font(.caption.bold())
                        .foregroundStyle(ad ? (frame.adSure ? Color.orange : Color.yellow) : Brand.accent)
                    if r.abstain { Text(L("unsicher")).font(.caption2).foregroundStyle(.orange) }
                    Spacer()
                    Text("\(r.ms) ms").font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
                } else {
                    Text(status.isEmpty ? "…" : L(status))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    Spacer()
                }
            }
            Group {
                if let r = result {
                    Text(L("Anlass: %@ · vor %lld s · %lld Prüfungen/min", r.reason, Int(Date().timeIntervalSince(r.at)), frame.checksLastMinute))
                        .font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
                }
                if let t = frameText {
                    Text(t).font(.caption2).foregroundStyle(.orange).lineLimit(2)
                }
                if let t = frame.visibleSinceBlack, t < 600 {
                    Text(L("Bild war vor %lld s noch schwarz (DRM), jetzt sichtbar", Int(t)))
                        .font(.caption2).foregroundStyle(.teal)
                        .help(L("Beobachtung: Film unter Kopierschutz schwarz, Werbung sichtbar? Steuert nichts."))
                }
                if result != nil, !status.isEmpty, !status.hasPrefix("bereit") {
                    Text(status).font(.caption2).foregroundStyle(.orange).lineLimit(2)
                }
            }
            .padding(.leading, 64)
        }
    }
}

struct MeterRow: View {
    let title: String
    let db: Float

    var body: some View {
        HStack {
            Text(title).font(.caption).frame(width: 64, alignment: .leading)
            GeometryReader { geo in
                let fraction = CGFloat(min(max((db + 60) / 60, 0), 1))   // -60 … 0 dBFS
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule()
                        .fill(db > -3 ? Color.orange : Brand.accent)
                        .frame(width: geo.size.width * fraction)
                }
            }
            .frame(height: 6)
        }
    }
}


struct BrowserRow: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let live = model.liveBrowserTabs
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Browser").font(.caption).frame(width: 64, alignment: .leading)
                if model.browserAdActive {
                    Label(String(format: L("Werbung – −%.0f dB"), model.browserAdDuck), systemImage: "megaphone.fill")
                        .font(.caption).foregroundStyle(.pink)
                } else {
                    Label(model.browserAdSummary, systemImage: live.isEmpty ? "puzzlepiece.extension" : "checkmark.circle")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
            }
            if model.transparentMode {
                ForEach(live) { t in
                    HStack(spacing: 6) {
                        Circle().fill(t.ad ? Color.pink : Color.green).frame(width: 6, height: 6)
                        Text("\(t.site)").font(.caption2.monospaced())
                        Text(t.ad ? "AD \(t.reason)" : (t.reason.isEmpty ? L("kein Ad") : t.reason))
                            .font(.caption2.monospaced()).foregroundStyle(t.ad ? .pink : .secondary).lineLimit(1)
                        if let s = t.adSince { Text(String(format: "%.0f s", Date().timeIntervalSince(s))).font(.caption2.monospaced()) }
                        Spacer()
                    }
                    .padding(.leading, 70)
                }
                if live.isEmpty {
                    Text(verbatim: "Server http://127.0.0.1:\(BrowserAdServer.port) – " + (model.browserServerUp ? L("läuft") : L("nicht bereit")))
                        .font(.caption2.monospaced()).foregroundStyle(.tertiary).padding(.leading, 70)
                }
            }
        }
    }
}

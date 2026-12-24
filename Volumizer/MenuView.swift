import SwiftUI
import AppKit

struct MenuView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            attention
            sourcePicker
            Divider()
            modePicker
            controls
            Divider()
            nowSection
            if model.debugMode {
                Divider()
                debugControls
            }
            Divider()
            footer
        }
        .padding(16)
        .frame(width: model.transparentMode ? 560 : 340)
    }

    // MARK: Kopf

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Volumizer").font(.headline)
                Text(statusText)
                    .font(.caption).foregroundStyle(model.adMutedNow ? Color.pink : Color.secondary)
            }
            Spacer()
            Toggle("", isOn: Binding(get: { model.isRunning }, set: { _ in model.toggleRunning() }))
                .toggleStyle(.switch)
                .labelsHidden()
                .help("Volumizer ein- oder ausschalten")
        }
    }

    private var statusText: String {
        guard model.isRunning else { return "Aus – du hörst den Originalton" }
        if model.adMutedNow { return "Werbung – Ton ist stumm" }
        if !model.processingOn { return "Vergleich: du hörst gerade den Originalton" }
        return "An – Action leiser, Dialoge lauter"
    }

    // MARK: Was du tun musst

    @ViewBuilder
    private var attention: some View {
        if let error = model.errorMessage {
            NoticeBox(icon: "exclamationmark.triangle.fill", color: .red, text: error)
        }
        if model.screenCaptureMissing {
            NoticeBox(icon: "rectangle.dashed.badge.record", color: .orange,
                      text: "Für den Bild-Check braucht Volumizer die Erlaubnis „Bildschirmaufnahme“. Einschalten, dann Volumizer neu starten.") {
                Button("Einstellungen öffnen") { model.openScreenCaptureSettings() }
                Button("Neu starten") { model.relaunch() }
            }
        }
        if model.extensionMissing {
            NoticeBox(icon: "puzzlepiece.extension", color: .orange,
                      text: "Chrome-Erweiterung nicht verbunden. Ohne sie wird neue Werbung meist nicht erkannt. In Chrome unter chrome://extensions den Entwicklermodus an, „Entpackte Erweiterung laden“ und diesen Ordner wählen, dann den Film-Tab neu laden.") {
                if model.browserExtensionFolder != nil {
                    Button("Ordner zeigen") { model.showBrowserExtensionFolder() }
                }
            }
        }
    }

    // MARK: Quelle & Modus

    private var sourcePicker: some View {
        HStack {
            Picker("Quelle", selection: $model.selectedSourceID) {
                Text("Gesamter Mac-Ton").tag("system")
                if !model.apps.isEmpty { Divider() }
                ForEach(model.apps) { app in
                    Text(app.isPlaying ? "\(app.name)  ♪" : app.name).tag(app.id)
                }
            }
            .help("Welcher Ton bearbeitet wird. „Gesamter Mac-Ton“ funktioniert immer.")
            Button { model.refreshApps() } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless)
                .help("App-Liste aktualisieren")
        }
    }

    /// Ein Modus = eine Vorgabe für die beiden Regler darunter. Welcher aktiv ist, sieht man sofort.
    private var modePicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("Modus", selection: Binding(
                get: { model.activePreset },
                set: { if let p = $0 { model.apply(p) } })) {
                ForEach(Preset.allCases) { preset in
                    Text(preset.rawValue).tag(Optional(preset))
                }
            }
            .pickerStyle(.segmented)
            Text(modeText)
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var modeText: String {
        switch model.activePreset {
        case .film: return "Film: ausgewogen für normale Lautstärke."
        case .night: return "Nacht: Action stark gedämpft, Dialoge deutlich lauter – für leise Abende."
        case .dialog: return "Nur Dialog: Stimmen so verständlich wie möglich."
        case nil: return "Eigene Einstellung – tippe oben einen Modus an, um zurückzusetzen."
        }
    }

    /// Die Kernfunktionen – mehr braucht es für einen entspannten Filmabend nicht.
    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            slider("Action leiser", value: $model.nightMode, range: 0...1,
                   text: strength(model.nightMode))
            slider("Dialoge lauter", value: $model.dialogBoost, range: 0...10,
                   text: strength(model.dialogBoost / 10))
            Toggle("Werbung stumm schalten", isOn: $model.adMute)
                .help("Bei Werbung wird der Ton stumm geschaltet und danach automatisch wieder eingeschaltet.")
            if !model.adMute {
                Text("Werbung wird dann nur leiser gemacht.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Toggle("Werbung auch am Bild erkennen (Test)", isOn: $model.layaOn)
                .help("laya schaut sich alle paar Sekunden das Bild an und sagt, ob es nach Werbung aussieht. Im Moment wird das nur angezeigt und schaltet noch nichts stumm. Braucht die Erlaubnis „Bildschirmaufnahme“.")
        }
    }

    private func strength(_ v: Double) -> String {
        switch v {
        case ..<0.05: return "aus"
        case ..<0.35: return "leicht"
        case ..<0.7: return "mittel"
        default: return "stark"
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
                Text("Jetzt gerade").font(.caption.bold()).foregroundStyle(.secondary)
                if !model.isRunning {
                    Text("Volumizer ist aus. Oben rechts einschalten.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    MeterRow(title: "Ton", db: model.meters.outputDB)
                    if model.adMutedNow {
                        Label("Werbung erkannt – stumm, kommt danach von selbst zurück",
                              systemImage: "speaker.slash.fill")
                            .font(.caption).foregroundStyle(.pink)
                        Button("Ist keine Werbung – Ton an") { model.rejectAd() }
                            .controlSize(.small)
                            .help("Fehlalarm: Ton sofort wieder an, dieser Abschnitt wird nicht mehr stumm geschaltet")
                    } else if model.sceneDetection {
                        SceneRow(meters: model.meters, showNumbers: model.debugMode)
                    }
                    if model.layaOn && !model.screenCaptureMissing {
                        PictureCheckRow(status: model.layaStatus, result: model.layaResult, frame: model.layaFrame)
                    }
                }
            }
        }
    }

    /// Rohwerte für die Fehlersuche, nur im Debug-Modus.
    @ViewBuilder
    private var debugReadouts: some View {
        Text("Messwerte").font(.caption.bold()).foregroundStyle(.secondary).padding(.top, 4)
        if !model.transparentMode {
            MeterRow(title: "Original", db: model.meters.inputDB)
            MeterRow(title: "Bearbeitet", db: model.meters.outputDB)
            HStack {
                Text("Regelung").font(.caption).frame(width: 64, alignment: .leading)
                Text(String(format: "Spitzen −%.0f dB · Angleichen %+.0f dB",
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
            Label("Plötzlich lauter Abschnitt – wird abgesenkt",
                  systemImage: "speaker.badge.exclamationmark")
                .font(.caption).foregroundStyle(.orange)
        }
    }

    // MARK: Debug

    private var debugControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Debug & Feinregler").font(.caption.bold()).foregroundStyle(.secondary)
            HStack {
                Label("Overlay über dem Video zeigt, was passiert", systemImage: "rectangle.inset.topright.filled")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: $model.overlayCorner) {
                    ForEach(OverlayCorner.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().controlSize(.small).fixedSize()
                .help("Ecke des Bildschirms für das Overlay")
            }

            Toggle("Originalton zum Vergleich", isOn: Binding(
                get: { !model.processingOn }, set: { model.processingOn = !$0 }))
                .disabled(model.transparentMode)
                .help("An = Volumizer bearbeitet kurz nichts, du hörst das Original. Wieder aus = bearbeitet.")

            group("Erkennung")
            Toggle("Stimmen, Musik und Action am Ton erkennen", isOn: $model.sceneDetection)
                .help("Ohne diese Erkennung wirken „Action leiser“ und „Dialoge lauter“ pauschal auf alles.")
            Toggle("Werbe-Signal von der Chrome-Erweiterung", isOn: $model.browserAdOn)
            if model.browserAdOn && !model.adMute {
                slider("Werbung im Browser leiser um", value: $model.browserAdDuck, range: 0...30,
                       text: String(format: "%.0f dB", model.browserAdDuck))
            }
            AdMasterToggle(ads: model.ads)

            group("Lautstärke")
            Toggle("Lautstärke über längere Zeit angleichen", isOn: $model.levelerOn)
                .help("Gleicht über Sekunden aus (leise Szenen lauter, laute leiser). „Action leiser“ fängt dagegen kurze Knaller sofort ab.")
            if model.levelerOn {
                slider("Plötzlich laute Abschnitte zusätzlich leiser", value: $model.adDuck, range: 0...15,
                       text: String(format: "%.0f dB", model.adDuck))
            }
            slider("Gesamtlautstärke", value: $model.outputGain, range: -12...6,
                   text: String(format: "%+.0f dB", model.outputGain))

            group("Anzeige")
            Toggle(isOn: $model.transparentMode) {
                Label("Live-Anzeige: Original und bearbeitet", systemImage: "waveform.path.ecg.rectangle")
            }
            .help("Menü bleibt offen und zeigt beide Signale nebeneinander")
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
            if model.remoteClients > 0 {
                Label("\(model.remoteClients)", systemImage: "iphone")
                    .font(.caption).foregroundStyle(.secondary)
                    .help("Verbundene iPhone-Fernbedienungen")
            }
            Spacer()
            Toggle(isOn: $model.debugMode) {
                Label("Debug", systemImage: "ladybug")
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .help("Overlay über dem Video und Feinregler einblenden")
            Button("Beenden") { model.stop(); NSApp.terminate(nil) }
                .buttonStyle(.borderless)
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
        case "schwarz": return ("Pausiert – der Film ist kopiergeschützt, das Bild ist schwarz", .secondary)
        case "fehlt": return ("Kein Film-Fenster zu sehen", .secondary)
        default: break
        }
        if let r = result {
            if r.choice == "werbung" {
                return ("Sieht nach Werbung aus (\(Int(r.adProbability * 100)) %) – schaltet noch nichts", frame.adSure ? .orange : .yellow)
            }
            return ("Sieht nach Film aus", .secondary)
        }
        if status.hasPrefix("Sidecar nicht gefunden") { return ("Nicht installiert (siehe README, laya-Experiment)", .orange) }
        if status.hasPrefix("Fehler") || status.contains("fehlgeschlagen") || status.contains("beendet") {
            return ("Funktioniert gerade nicht – Details unter Debug", .orange)
        }
        return ("Startet …", .secondary)
    }

    var body: some View {
        let (text, color) = line
        HStack(alignment: .firstTextBaseline) {
            Text("Bild").font(.caption).frame(width: 64, alignment: .leading)
            Text(text).font(.caption).foregroundStyle(color).lineLimit(2)
            Spacer()
        }
    }
}

struct SceneRow: View {
    let meters: DSPMeters
    var showNumbers = true

    private var label: (String, String, Color) {
        guard meters.sceneActive > 0.5 else { return ("Hört zu …", "waveform", .secondary) }
        if meters.sceneAction > 0.35 { return ("Action – wird leiser gemacht", "burst", .orange) }
        if meters.sceneSpeech > 0.4 && meters.sceneSpeech >= meters.sceneMusic {
            return ("Dialog – Stimmen werden lauter", "person.wave.2", .accentColor)
        }
        if meters.sceneMusic > 0.4 { return ("Musik", "music.note", .purple) }
        return ("Ruhige Szene / Geräusche", "waveform", .secondary)
    }

    var body: some View {
        let (text, icon, color) = label
        HStack {
            Text("Szene").font(.caption).frame(width: 64, alignment: .leading)
            Label(text, systemImage: icon).font(.caption).foregroundStyle(color)
            Spacer()
            if showNumbers {
            Text(String(format: "Sprache %.0f · Musik %.0f · Action %.0f",
                        meters.sceneSpeech * 100, meters.sceneMusic * 100, meters.sceneAction * 100))
                .font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
                .help("Erkennungssicherheit in %")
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
        case "schwarz": return "Bild schwarz (DRM-Film) – laya pausiert"
        case "keine Erlaubnis": return "Bildschirmaufnahme nicht erlaubt – in den Systemeinstellungen erlauben, dann Volumizer neu starten"
        case "fehlt": return "Kein Fenster der Quelle sichtbar"
        default: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text("laya roh").font(.caption).frame(width: 64, alignment: .leading)
                if let r = result {
                    let ad = r.choice == "werbung"
                    Text(ad ? "Werbung \(Int(r.adProbability * 100)) %" : "Film (Werbung \(Int(r.adProbability * 100)) %)")
                        .font(.caption.bold())
                        .foregroundStyle(ad ? (frame.adSure ? Color.orange : Color.yellow) : Color.accentColor)
                    if r.abstain { Text("unsicher").font(.caption2).foregroundStyle(.orange) }
                    Spacer()
                    Text("\(r.ms) ms").font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
                } else {
                    Text(status.isEmpty ? "…" : status)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    Spacer()
                }
            }
            Group {
                if let r = result {
                    Text("Anlass: \(r.reason) · vor \(Int(Date().timeIntervalSince(r.at))) s · \(frame.checksLastMinute) Prüfungen/min")
                        .font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
                }
                if let t = frameText {
                    Text(t).font(.caption2).foregroundStyle(.orange).lineLimit(2)
                }
                if let t = frame.visibleSinceBlack, t < 600 {
                    Text("Bild war vor \(Int(t)) s noch schwarz (DRM), jetzt sichtbar")
                        .font(.caption2).foregroundStyle(.teal)
                        .help("Beobachtung: Film unter Kopierschutz schwarz, Werbung sichtbar? Steuert nichts.")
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
                        .fill(db > -3 ? Color.orange : Color.accentColor)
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
                    Label(String(format: "Werbung – −%.0f dB", model.browserAdDuck), systemImage: "megaphone.fill")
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
                        Text(t.ad ? "AD \(t.reason)" : (t.reason.isEmpty ? "kein Ad" : t.reason))
                            .font(.caption2.monospaced()).foregroundStyle(t.ad ? .pink : .secondary).lineLimit(1)
                        if let s = t.adSince { Text(String(format: "%.0f s", Date().timeIntervalSince(s))).font(.caption2.monospaced()) }
                        Spacer()
                        Text(t.title).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                    }
                    .padding(.leading, 70)
                }
                if live.isEmpty {
                    Text("Server http://127.0.0.1:\(BrowserAdServer.port) – \(model.browserServerUp ? "läuft" : "nicht bereit")")
                        .font(.caption2.monospaced()).foregroundStyle(.tertiary).padding(.leading, 70)
                }
            }
        }
    }
}

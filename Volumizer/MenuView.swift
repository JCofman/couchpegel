import SwiftUI
import AppKit

struct MenuView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            sourcePicker
            Divider()
            presets
            controls
            Divider()
            meterSection
            if let error = model.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.debugMode {
                Divider()
                debugControls
            }
            Divider()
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
                .help("Experimente und Feinregler einblenden (laya, Transparent-Modus, A/B …)")
                Button("Beenden") { model.stop(); NSApp.terminate(nil) }
                    .buttonStyle(.borderless)
            }
        }
        .padding(16)
        .frame(width: model.transparentMode ? 560 : 320)
    }

    // MARK: Teile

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
        }
    }

    private var statusText: String {
        guard model.isRunning else { return "Aus" }
        if model.adMutedNow { return "Werbung – Ton ist stumm" }
        return "Aktiv – Action leiser, Dialoge lauter"
    }

    private var sourcePicker: some View {
        HStack {
            Picker("Quelle", selection: $model.selectedSourceID) {
                Text("Gesamter Mac-Ton").tag("system")
                if !model.apps.isEmpty { Divider() }
                ForEach(model.apps) { app in
                    Text(app.isPlaying ? "\(app.name)  ♪" : app.name).tag(app.id)
                }
            }
            Button { model.refreshApps() } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless)
                .help("App-Liste aktualisieren")
        }
    }

    private var presets: some View {
        HStack {
            ForEach(Preset.allCases) { preset in
                Button(preset.rawValue) { model.apply(preset) }
                    .controlSize(.small)
            }
            Spacer()
            if model.debugMode && !model.transparentMode {
                Toggle("A/B", isOn: $model.processingOn)
                    .toggleStyle(.button)
                    .controlSize(.small)
                    .help("Aus = Originalton zum Vergleichen")
            }
        }
    }

    /// Die drei Kernfunktionen – mehr braucht es für einen entspannten Filmabend nicht.
    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            slider("Action leiser", value: $model.nightMode, range: 0...1,
                   text: String(format: "%.0f %%", model.nightMode * 100))
            slider("Dialoge lauter", value: $model.dialogBoost, range: 0...10,
                   text: String(format: "+%.0f dB", model.dialogBoost))
            Toggle("Werbung stumm schalten", isOn: $model.adMute)
                .help("Bei Werbung (Chrome-Erweiterung auf YouTube/Prime/Netflix oder sicher erkannter Werbespot) wird der Ton stumm geschaltet und danach automatisch wieder eingeschaltet.")
            if !model.adMute {
                Text("Werbung wird dann nur leiser geregelt.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    /// Feinregler und Experimente, nur im Debug-Modus.
    private var debugControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Debug & Experimente").font(.caption.bold()).foregroundStyle(.secondary)
            Toggle("Szenen-Erkennung (KI, auf dem Mac)", isOn: $model.sceneDetection)
                .help("Erkennt Sprache, Musik und Schüsse/Explosionen. Ohne sie wirken Dialog- und Action-Regler pauschal.")
            Toggle("Browser-Werbesignal (Erweiterung)", isOn: $model.browserAdOn)
                .help("Chrome-Erweiterung meldet Werbung auf YouTube, Prime Video, Netflix")
            if model.browserAdOn && !model.adMute {
                slider("Werbung im Browser leiser", value: $model.browserAdDuck, range: 0...30,
                       text: String(format: "−%.0f dB", model.browserAdDuck))
            }
            AdMasterToggle(ads: model.ads)
            Toggle("Lautstärke-Ausgleich", isOn: $model.levelerOn)
            if model.levelerOn {
                slider("Laute Abschnitte extra leiser", value: $model.adDuck, range: 0...15,
                       text: String(format: "−%.0f dB", model.adDuck))
            }
            slider("Ausgangspegel", value: $model.outputGain, range: -12...6,
                   text: String(format: "%+.0f dB", model.outputGain))
            Toggle("laya-Test (Debug-Anzeige)", isOn: $model.layaOn)
                .help("Experiment: laya bewertet alle ~6 s, welche Szene läuft. Steuert nichts, zeigt nur an. Braucht den Python-Sidecar.")
            if model.layaOn {
                Toggle("Standbild mit auswerten (braucht Bildschirmaufnahme)", isOn: $model.layaImageOn)
                    .padding(.leading, 18)
            }
            Toggle(isOn: $model.transparentMode) {
                Label("Transparent-Modus", systemImage: "waveform.path.ecg.rectangle")
            }
            .help("Menü bleibt offen und zeigt Original und Angepasst live nebeneinander")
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

    @ViewBuilder
    private var meterSection: some View {
        if model.transparentMode {
            VStack(alignment: .leading, spacing: 6) {
                TransparentPanel(app: model, model: model.transparent)
                sceneAndLaya
            }
        } else {
            classicMeters
        }
    }

    @ViewBuilder
    private var sceneAndLaya: some View {
        if model.browserAdOn { BrowserRow(model: model) }
        AdDetectionPanel(ads: model.ads, running: model.isRunning, levelerOn: model.levelerOn)
        if model.isRunning && model.sceneDetection {
            SceneRow(meters: model.meters)
        }
        if model.layaOn {
            LayaRow(status: model.layaStatus, result: model.layaResult,
                    running: model.isRunning, sceneOn: model.sceneDetection)
        }
    }

    private var classicMeters: some View {
        VStack(alignment: .leading, spacing: 6) {
            MeterRow(title: "Eingang", db: model.meters.inputDB)
            MeterRow(title: "Ausgang", db: model.meters.outputDB)
            if model.adMutedNow {
                Label("Werbung erkannt – stumm, kommt danach automatisch zurück",
                      systemImage: "speaker.slash.fill")
                    .font(.caption).foregroundStyle(.pink)
            }
            if model.isRunning && model.sceneDetection {
                SceneRow(meters: model.meters)
            }
            if model.debugMode {
                HStack {
                    Text("Dämpfung").font(.caption).frame(width: 64, alignment: .leading)
                    Text(String(format: "%.0f dB Spitzen · %+.0f dB Ausgleich",
                                model.meters.compressionDB, model.meters.levelerDB))
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                if model.layaOn {
                    LayaRow(status: model.layaStatus, result: model.layaResult,
                            running: model.isRunning, sceneOn: model.sceneDetection)
                }
                if model.browserAdOn { BrowserRow(model: model) }
                AdDetectionSummary(ads: model.ads)
                if model.meters.loudSegment > 0.5 {
                    Label("Lauter Abschnitt erkannt – wird abgesenkt",
                          systemImage: "speaker.badge.exclamationmark")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
    }
}

struct SceneRow: View {
    let meters: DSPMeters

    private var label: (String, String, Color) {
        guard meters.sceneActive > 0.5 else { return ("Hört zu …", "waveform", .secondary) }
        if meters.sceneAction > 0.35 { return ("Action – wird gedämpft", "burst", .orange) }
        if meters.sceneSpeech > 0.4 && meters.sceneSpeech >= meters.sceneMusic {
            return (String(format: "Dialog – Sprache %+.1f dB", meters.effectiveBoostDB), "person.wave.2", .accentColor)
        }
        if meters.sceneMusic > 0.4 { return ("Musik", "music.note", .purple) }
        return ("Geräusche", "waveform", .secondary)
    }

    var body: some View {
        let (text, icon, color) = label
        HStack {
            Text("Szene").font(.caption).frame(width: 64, alignment: .leading)
            Label(text, systemImage: icon).font(.caption).foregroundStyle(color)
            Spacer()
            Text(String(format: "S %.0f · M %.0f · A %.0f",
                        meters.sceneSpeech * 100, meters.sceneMusic * 100, meters.sceneAction * 100))
                .font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
                .help("Sprache · Musik · Action in %")
        }
    }
}

struct LayaRow: View {
    let status: String
    let result: LayaResult?
    let running: Bool
    let sceneOn: Bool

    private func name(_ c: String) -> String {
        ["dialog": "Dialog", "action": "Action", "musik": "Musik", "werbung": "Werbung", "ruhig": "Ruhig"][c] ?? c
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text("laya").font(.caption).frame(width: 64, alignment: .leading)
                if let r = result {
                    let p = r.probabilities.first?.1 ?? 0
                    Text("\(name(r.choice)) \(Int(p * 100)) %")
                        .font(.caption.bold())
                        .foregroundStyle(r.abstain ? Color.secondary : Color.accentColor)
                    if r.abstain { Text("unsicher").font(.caption2).foregroundStyle(.orange) }
                    Spacer()
                    Text("\(r.latencyMS) ms").font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
                        .help("Gesamt, davon Whisper \(r.asrMS) ms")
                } else {
                    Text(!running ? "wartet auf Start" : (!sceneOn ? "braucht Szenen-Erkennung" : (status.isEmpty ? "…" : status)))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    Spacer()
                }
            }
            if let r = result {
                Text(r.probabilities.prefix(5).map { "\(name($0.0)) \(Int($0.1 * 100))" }.joined(separator: " · "))
                    .font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
                    .padding(.leading, 64)
                imageLine(r)
                if !r.transcript.isEmpty {
                    Text("„\(r.transcript)“")
                        .font(.caption2).italic().foregroundStyle(.secondary).lineLimit(2)
                        .padding(.leading, 64)
                }
                if !status.isEmpty && !status.hasPrefix("bereit") {
                    Text(status).font(.caption2).foregroundStyle(.orange).padding(.leading, 64).lineLimit(2)
                }
            }
        }
    }
}

extension LayaRow {
    /// Zweite Meinung: dieselbe Frage mit Standbild der Szene.
    @ViewBuilder
    func imageLine(_ r: LayaResult) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: "photo").font(.caption2).foregroundStyle(.secondary)
            if let c = r.imageChoice {
                let p = r.imageProbabilities.first?.1 ?? 0
                Text("+ Bild: \(name(c)) \(Int(p * 100)) %")
                    .font(.caption.bold())
                    .foregroundStyle(c == "werbung" ? Color.orange : (r.imageAbstain ? Color.secondary : Color.accentColor))
                if r.imageAbstain { Text("unsicher").font(.caption2).foregroundStyle(.orange) }
                let w = r.imageProbabilities.first { $0.0 == "werbung" }?.1 ?? 0
                Text("Werbung \(Int(w * 100))").font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
                Spacer()
                Text("\(r.imageMS) ms").font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
            } else if let e = r.imageError {
                Text("Bild-Fehler: \(e)").font(.caption2).foregroundStyle(.red).lineLimit(2)
            } else {
                Text(frameText(r.frame)).font(.caption2).foregroundStyle(.orange).lineLimit(2)
            }
        }
        .padding(.leading, 64)
    }

    func frameText(_ f: String) -> String {
        switch f {
        case "schwarz": return "Bild schwarz – vermutlich DRM-Schutz (Netflix/Prime …), nur Ton"
        case "keine Erlaubnis": return "Bildschirmaufnahme nicht erlaubt – in den Systemeinstellungen erlauben, dann Volumizer neu starten"
        case "fehlt": return "Kein Fenster der Quelle sichtbar, nur Ton"
        default: return "Standbild aus, nur Ton"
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

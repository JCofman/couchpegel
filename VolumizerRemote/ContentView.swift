import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var client: RemoteClient

    var body: some View {
        NavigationStack {
            Group {
                if client.isConnected && client.hasState {
                    ControlView()
                } else {
                    ConnectView()
                }
            }
            .navigationTitle("Volumizer")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { macMenu }
            }
        }
    }

    private var macMenu: some View {
        Menu {
            if client.macs.isEmpty {
                Text("Kein Mac gefunden")
            }
            ForEach(client.macs) { mac in
                Button {
                    client.connect(to: mac)
                } label: {
                    if client.status == .connected(mac.name) {
                        Label(mac.name, systemImage: "checkmark")
                    } else {
                        Text(mac.name)
                    }
                }
            }
            if client.isConnected {
                Divider()
                Button("Trennen", role: .destructive) { client.disconnect() }
            }
        } label: {
            Image(systemName: client.isConnected ? "laptopcomputer" : "laptopcomputer.slash")
        }
    }
}

// MARK: - Verbinden

struct ConnectView: View {
    @EnvironmentObject private var client: RemoteClient

    var body: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    switch client.status {
                    case .failed(let message):
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(message).font(.callout)
                    case .connecting(let name):
                        ProgressView()
                        Text("Verbinde mit \(name) …")
                    case .connected(let name):
                        ProgressView()
                        Text("Verbunden mit \(name), lade Einstellungen …")
                    default:
                        ProgressView()
                        Text("Suche Volumizer im WLAN …")
                    }
                }
                .padding(.vertical, 4)
            }

            if !client.macs.isEmpty {
                Section("Gefundene Macs") {
                    ForEach(client.macs) { mac in
                        Button {
                            client.connect(to: mac)
                        } label: {
                            Label(mac.name, systemImage: "laptopcomputer")
                        }
                    }
                }
            }

            Section("Falls nichts gefunden wird") {
                Label("Volumizer läuft auf dem Mac (Symbol in der Menüleiste)", systemImage: "menubar.rectangle")
                Label("iPhone und Mac sind im selben WLAN", systemImage: "wifi")
                Label("Zugriff aufs lokale Netzwerk erlaubt: Einstellungen → Volumizer", systemImage: "network")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Steuerung

struct ControlView: View {
    @EnvironmentObject private var client: RemoteClient

    private var state: RemoteState { client.state }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                powerCard
                presetSection
                volumeCard
                fineTuningCard
                if state.isRunning { liveCard }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .sensoryFeedback(.selection, trigger: state.activePreset)
        .sensoryFeedback(.impact(weight: .medium), trigger: state.isRunning)
        .animation(.snappy, value: state.isRunning)
        .animation(.snappy, value: state.activePreset)
    }

    // Ein/Aus

    private var powerCard: some View {
        Card {
            VStack(spacing: 14) {
                Button {
                    client.setRunning(!state.isRunning)
                } label: {
                    ZStack {
                        Circle()
                            .fill(state.isRunning ? Color.mint : Color(.tertiarySystemFill))
                            .shadow(color: state.isRunning ? .mint.opacity(0.6) : .clear, radius: 24)
                        Image(systemName: "power")
                            .font(.system(size: 44, weight: .semibold))
                            .foregroundStyle(state.isRunning ? Color.black : Color.secondary)
                    }
                    .frame(width: 120, height: 120)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(state.isRunning ? "Volumizer ausschalten" : "Volumizer einschalten")

                VStack(spacing: 4) {
                    Text(state.isRunning ? "Ton wird ausgeglichen" : "Aus")
                        .font(.headline)
                    Text("\(state.sourceName) → \(state.outputDevice)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                if let error = state.errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    // Modi

    private var presetSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionTitle("Modus")
                Spacer()
                if state.activePreset == nil {
                    Text("Eigene Einstellung").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 10) {
                ForEach(Preset.allCases) { preset in
                    PresetButton(preset: preset, selected: state.activePreset == preset) {
                        client.choose(preset)
                    }
                }
            }
        }
    }

    // Lautstärke

    private var volumeCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 16) {
                SectionTitle("Lautstärke")
                if state.systemVolume != nil {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Mac")
                            Spacer()
                            Text("\(Int((state.systemVolume ?? 0) * 100)) %")
                                .monospacedDigit().foregroundStyle(.secondary)
                        }
                        HStack {
                            Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                            Slider(value: Binding(
                                get: { client.state.systemVolume ?? 0 },
                                set: { v in client.binding(\.systemVolume) { RemoteCommand(systemVolume: $0) }.wrappedValue = v }
                            ), in: 0...1)
                            Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Text("Das Ausgabegerät des Macs hat keine regelbare Lautstärke.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                LabeledSlider(title: "Volumizer-Pegel",
                              value: client.binding(\.outputGain) { RemoteCommand(outputGain: $0) },
                              range: -12...6,
                              text: String(format: "%+.0f dB", state.outputGain))
            }
        }
    }

    // Feineinstellung

    private var fineTuningCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 16) {
                SectionTitle("Feineinstellung")
                LabeledSlider(title: "Dialoge anheben",
                              value: client.binding(\.dialogBoost) { RemoteCommand(dialogBoost: $0) },
                              range: 0...10,
                              text: String(format: "+%.0f dB", state.dialogBoost))
                LabeledSlider(title: "Ballerszenen dämpfen",
                              value: client.binding(\.nightMode) { RemoteCommand(nightMode: $0) },
                              range: 0...1,
                              text: String(format: "%.0f %%", state.nightMode * 100))
                Toggle("Lautstärke-Ausgleich (Werbung)",
                       isOn: client.binding(\.levelerOn) { RemoteCommand(levelerOn: $0) })
                if state.levelerOn {
                    LabeledSlider(title: "Laute Abschnitte extra leiser",
                                  value: client.binding(\.adDuck) { RemoteCommand(adDuck: $0) },
                                  range: 0...15,
                                  text: String(format: "−%.0f dB", state.adDuck))
                }
                Divider()
                Toggle(isOn: Binding(
                    get: { !client.state.processingOn },
                    set: { v in client.binding(\.processingOn) { RemoteCommand(processingOn: $0) }.wrappedValue = !v }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Original anhören")
                        Text("Zum Vergleich ohne Bearbeitung").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // Live-Pegel

    private var liveCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle("Live")
                Meter(title: "Eingang", db: state.inputDB)
                Meter(title: "Ausgang", db: state.outputDB)
                Text(String(format: "Spitzen −%.0f dB · Ausgleich %+.0f dB", state.compressionDB, state.levelerDB))
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                if state.loudSegment {
                    Label("Lauter Abschnitt erkannt (Werbung/Action), wird abgesenkt",
                          systemImage: "speaker.badge.exclamationmark.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .transition(.opacity)
                }
            }
        }
    }
}

// MARK: - Bausteine

struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(16)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased())
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .tracking(0.8)
    }
}

struct PresetButton: View {
    let preset: Preset
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: preset.symbol)
                    .font(.title2)
                    .frame(height: 28)
                Text(preset.rawValue)
                    .font(.subheadline.weight(.semibold))
                Text(preset.subtitle)
                    .font(.caption2)
                    .foregroundStyle(selected ? Color.black.opacity(0.7) : Color.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2, reservesSpace: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .padding(.horizontal, 6)
            .foregroundStyle(selected ? Color.black : Color.primary)
            .background(selected ? Color.mint : Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct LabeledSlider: View {
    let title: String
    let value: Binding<Double>
    let range: ClosedRange<Double>
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(text).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
        }
    }
}

struct Meter: View {
    let title: String
    let db: Float

    var body: some View {
        HStack {
            Text(title).font(.caption).frame(width: 64, alignment: .leading)
            GeometryReader { geo in
                let fraction = CGFloat(min(max((db + 60) / 60, 0), 1))   // -60 … 0 dBFS
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(.tertiarySystemFill))
                    Capsule()
                        .fill(db > -3 ? Color.orange : Color.mint)
                        .frame(width: geo.size.width * fraction)
                        .animation(.linear(duration: 0.2), value: fraction)
                }
            }
            .frame(height: 8)
        }
    }
}

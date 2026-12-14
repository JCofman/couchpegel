import Foundation
import Network
import SwiftUI

/// Findet Macs mit Volumizer im WLAN (Bonjour) und hält die Verbindung.
@MainActor
final class RemoteClient: ObservableObject {
    struct FoundMac: Identifiable, Hashable {
        let name: String
        let endpoint: NWEndpoint
        var id: String { name }
    }

    enum Status: Equatable {
        case searching
        case connecting(String)
        case connected(String)
        case failed(String)
    }

    @Published private(set) var macs: [FoundMac] = []
    @Published private(set) var status: Status = .searching
    /// Zustand des Macs. Wird beim Bedienen sofort lokal geändert, damit die Regler nicht springen.
    @Published var state = RemoteState()
    @Published private(set) var hasState = false

    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var framer = LineFramer()
    private var lastLocalEdit = Date.distantPast
    private var reconnectWork: DispatchWorkItem?

    private var lastMacName: String {
        get { UserDefaults.standard.string(forKey: "lastMacName") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "lastMacName") }
    }

    var isConnected: Bool { if case .connected = status { return true } else { return false } }

    // MARK: Suchen

    func startBrowsing() {
        guard browser == nil else { return }
        let parameters = NWParameters()
        parameters.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: RemoteProtocol.serviceType, domain: nil), using: parameters)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated { self?.updateResults(results) }
        }
        browser.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch state {
                case .failed(let error):
                    self.status = .failed("Suche fehlgeschlagen: \(error.localizedDescription)")
                    self.browser?.cancel()
                    self.browser = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                        MainActor.assumeIsolated { self?.startBrowsing() }
                    }
                case .waiting:
                    // Meist: Zugriff auf lokales Netzwerk wurde abgelehnt.
                    if !self.isConnected {
                        self.status = .failed("Kein Zugriff aufs lokale Netzwerk. Erlauben unter Einstellungen → Volumizer → Lokales Netzwerk.")
                    }
                default:
                    break
                }
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    private func updateResults(_ results: Set<NWBrowser.Result>) {
        macs = results.compactMap { result in
            if case let .service(name, _, _, _) = result.endpoint {
                return FoundMac(name: name, endpoint: result.endpoint)
            }
            return nil
        }
        .sorted { $0.name < $1.name }

        // Automatisch verbinden: zuletzt genutzter Mac, oder der einzige gefundene
        guard connection == nil else { return }
        if let last = macs.first(where: { $0.name == lastMacName }) {
            connect(to: last)
        } else if macs.count == 1 {
            connect(to: macs[0])
        }
    }

    // MARK: Verbinden

    func connect(to mac: FoundMac) {
        reconnectWork?.cancel()
        connection?.cancel()
        framer = LineFramer()
        hasState = false
        lastMacName = mac.name
        status = .connecting(mac.name)

        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        let connection = NWConnection(to: mac.endpoint, using: parameters)
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            MainActor.assumeIsolated {
                guard let self, let connection, connection === self.connection else { return }
                switch state {
                case .ready:
                    self.status = .connected(mac.name)
                case .failed, .cancelled:
                    self.connectionLost(mac)
                case .waiting(let error):
                    self.status = .failed(error.localizedDescription)
                    self.connectionLost(mac)
                default:
                    break
                }
            }
        }
        self.connection = connection
        connection.start(queue: .main)
        receive(on: connection)
    }

    func disconnect() {
        reconnectWork?.cancel()
        connection?.cancel()
        connection = nil
        hasState = false
        status = .searching
    }

    private func connectionLost(_ mac: FoundMac) {
        connection?.cancel()
        connection = nil
        hasState = false
        if case .failed = status {} else { status = .connecting(mac.name) }
        // In 2 s erneut versuchen, falls der Mac noch auffindbar ist
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.connection == nil else { return }
                if let again = self.macs.first(where: { $0.name == mac.name }) {
                    self.connect(to: again)
                } else {
                    self.status = .searching
                }
            }
        }
        reconnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    private func receive(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self, weak connection] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self, let connection, connection === self.connection else { return }
                if let data, !data.isEmpty {
                    for line in self.framer.append(data) {
                        if let incoming = LineFramer.decode(RemoteState.self, from: line) {
                            self.apply(incoming)
                        }
                    }
                }
                if isComplete || error != nil {
                    connection.cancel()
                } else {
                    self.receive(on: connection)
                }
            }
        }
    }

    private func apply(_ incoming: RemoteState) {
        hasState = true
        if Date().timeIntervalSince(lastLocalEdit) < 1.0 {
            // Gerade bedient: Regler nicht überschreiben, nur Status und Pegel übernehmen
            var merged = state
            merged.isRunning = incoming.isRunning
            merged.macName = incoming.macName
            merged.sourceName = incoming.sourceName
            merged.outputDevice = incoming.outputDevice
            merged.errorMessage = incoming.errorMessage
            merged.inputDB = incoming.inputDB
            merged.outputDB = incoming.outputDB
            merged.compressionDB = incoming.compressionDB
            merged.levelerDB = incoming.levelerDB
            merged.loudSegment = incoming.loudSegment
            state = merged
        } else {
            state = incoming
        }
    }

    // MARK: Befehle

    func send(_ command: RemoteCommand) {
        guard let connection, isConnected, let data = LineFramer.encode(command) else { return }
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    /// Binding für einen Regler: ändert sofort lokal und schickt den Wert an den Mac.
    func binding<T>(_ keyPath: WritableKeyPath<RemoteState, T>,
                    _ makeCommand: @escaping (T) -> RemoteCommand) -> Binding<T> {
        Binding(
            get: { self.state[keyPath: keyPath] },
            set: { newValue in
                self.lastLocalEdit = Date()
                self.state[keyPath: keyPath] = newValue
                self.state.activePreset = Preset.matching(
                    dialogBoost: self.state.dialogBoost, nightMode: self.state.nightMode,
                    adDuck: self.state.adDuck, levelerOn: self.state.levelerOn)
                self.send(makeCommand(newValue))
            }
        )
    }

    func setRunning(_ on: Bool) {
        lastLocalEdit = Date()
        state.isRunning = on
        send(RemoteCommand(running: on))
    }

    func choose(_ preset: Preset) {
        lastLocalEdit = Date()
        state.activePreset = preset
        state.dialogBoost = preset.dialogBoost
        state.nightMode = preset.nightMode
        state.adDuck = preset.adDuck
        state.levelerOn = true
        state.processingOn = true
        send(RemoteCommand(preset: preset))
    }
}

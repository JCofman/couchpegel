import Foundation
import Network

/// Bietet die Fernbedienung im lokalen Netz an (Bonjour: _volumizer._tcp).
/// Alle Rückrufe laufen auf der Main-Queue.
final class RemoteServer {
    var onCommand: ((RemoteCommand) -> Void)?
    var onClientsChanged: ((Int) -> Void)?
    /// Neuer Client ist bereit – aktuellen Zustand schicken.
    var onClientReady: (() -> Void)?

    private var listener: NWListener?
    private var peers: [ObjectIdentifier: Peer] = [:]
    private var serviceName = "Mac"

    private final class Peer {
        let connection: NWConnection
        var framer = LineFramer()
        var ready = false
        init(_ connection: NWConnection) { self.connection = connection }
    }

    var clientCount: Int { peers.values.filter(\.ready).count }

    func start(name: String) {
        serviceName = name
        startListener()
    }

    func stop() {
        listener?.cancel()
        listener = nil
        peers.values.forEach { $0.connection.cancel() }
        peers.removeAll()
    }

    func broadcast(_ state: RemoteState) {
        guard clientCount > 0, let data = LineFramer.encode(state) else { return }
        for peer in peers.values where peer.ready {
            peer.connection.send(content: data, completion: .contentProcessed { _ in })
        }
    }

    // MARK: Intern

    private func startListener() {
        do {
            let parameters = NWParameters.tcp
            parameters.includePeerToPeer = true
            let listener = try NWListener(using: parameters)
            listener.service = NWListener.Service(name: serviceName, type: RemoteProtocol.serviceType)
            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                if case .failed(let error) = state {
                    print("Volumizer-Fernbedienung: Listener-Fehler \(error) – neuer Versuch in 3 s")
                    listener?.cancel()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self?.startListener() }
                }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            print("Volumizer-Fernbedienung: konnte nicht starten: \(error)")
        }
    }

    private func accept(_ connection: NWConnection) {
        let peer = Peer(connection)
        let key = ObjectIdentifier(peer)
        peers[key] = peer

        connection.stateUpdateHandler = { [weak self, weak peer] state in
            guard let self, let peer else { return }
            switch state {
            case .ready:
                peer.ready = true
                self.onClientsChanged?(self.clientCount)
                self.onClientReady?()
            case .failed, .cancelled:
                self.drop(peer)
            default:
                break
            }
        }
        connection.start(queue: .main)
        receive(peer)
    }

    private func receive(_ peer: Peer) {
        peer.connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self, weak peer] data, _, isComplete, error in
            guard let self, let peer else { return }
            if let data, !data.isEmpty {
                for line in peer.framer.append(data) {
                    if let command = LineFramer.decode(RemoteCommand.self, from: line) {
                        self.onCommand?(command)
                    }
                }
            }
            if isComplete || error != nil {
                self.drop(peer)
            } else {
                self.receive(peer)
            }
        }
    }

    private func drop(_ peer: Peer) {
        let key = ObjectIdentifier(peer)
        guard peers[key] != nil else { return }
        peers[key] = nil
        peer.connection.cancel()
        onClientsChanged?(clientCount)
    }
}

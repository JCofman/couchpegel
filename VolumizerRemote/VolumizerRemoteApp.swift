import SwiftUI

@main
struct VolumizerRemoteApp: App {
    @StateObject private var client = RemoteClient()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(client)
                .preferredColorScheme(.dark)          // Fernbedienung fürs Filmeschauen: dunkel
                .tint(.mint)
                .onAppear { client.startBrowsing() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { client.startBrowsing() }
                }
        }
    }
}

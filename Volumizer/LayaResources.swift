import Foundation

/// Reicht der Mac für den Bild-Check? laya braucht rund 2 GB Arbeitsspeicher, die Modelle und Pakete rund 5 GB Platte.
enum LayaResources {
    static let minInstalledGB = 16.0      // darunter wird es neben Browser und Film eng
    static let minFreeGB = 4.0            // beim Start frei
    static let minDiskGB = 10.0           // nur, solange die Modelle noch geladen werden müssen

    static var installedGB: Double { Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824 }

    /// Verfügbarer Arbeitsspeicher laut macOS (Prozentwert der Speicherverwaltung).
    static var freeGB: Double {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_level", &level, &size, nil, 0) == 0 else { return 0 }
        return installedGB * Double(level) / 100
    }

    private static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    private static var modelsPresent: Bool {
        ["models--nandakishorm--vega-U", "models--Qwen--Qwen3.5-0.8B"].allSatisfy {
            FileManager.default.fileExists(atPath: home.appendingPathComponent(".cache/huggingface/hub/\($0)/snapshots").path)
        }
    }

    private static var diskGB: Double {
        let v = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return Double(v?.volumeAvailableCapacityForImportantUsage ?? 0) / 1_000_000_000
    }

    /// Warum der Bild-Check auf diesem Mac nicht geht (nil = geht). Ändert sich während des Laufs kaum.
    static func unavailableReason() -> String? {
        if LayaClient.sidecarDirectory() == nil { return L("Nicht installiert (siehe docs/DEVELOPMENT.md)") }
        return unavailableReason(installedGB: installedGB, modelsPresent: modelsPresent, diskGB: diskGB)
    }

    static func unavailableReason(installedGB: Double, modelsPresent: Bool, diskGB: Double) -> String? {
        if installedGB < minInstalledGB { return L("Dieser Mac hat zu wenig Arbeitsspeicher (mindestens 16 GB)") }
        if !modelsPresent && diskGB < minDiskGB { return L("Zu wenig freier Speicherplatz (mindestens 10 GB)") }
        return nil
    }
}

import CoreAudio
import AudioToolbox
import AppKit

// MARK: - Fehler

struct CoreAudioError: LocalizedError {
    let status: OSStatus
    let what: String
    init(_ status: OSStatus, _ what: String) { self.status = status; self.what = what }

    var errorDescription: String? {
        // OSStatus ist oft ein 4-Zeichen-Code, z. B. 'who?'
        let n = UInt32(bitPattern: status)
        let bytes = [UInt8((n >> 24) & 0xFF), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)]
        let fourCC = bytes.allSatisfy { $0 >= 32 && $0 < 127 } ? " ('\(String(bytes: bytes, encoding: .ascii) ?? "")')" : ""
        return L("%@ fehlgeschlagen: %@", what, "\(status)\(fourCC)")
    }
}

/// Verständliche Fehlermeldung ohne Statuscode.
struct VolumizerError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// MARK: - Eigenschaften lesen

extension AudioObjectID {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static let unknown = AudioObjectID(kAudioObjectUnknown)

    private func address(_ selector: AudioObjectPropertySelector,
                         _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    /// Liest einen Wert fester Größe (UInt32, pid_t, Float64, AudioStreamBasicDescription …).
    func read<T>(_ selector: AudioObjectPropertySelector,
                 scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                 initial: T) throws -> T {
        var addr = address(selector, scope)
        var size = UInt32(MemoryLayout<T>.size)
        var value = initial
        let err = withUnsafeMutablePointer(to: &value) { ptr in
            AudioObjectGetPropertyData(self, &addr, 0, nil, &size, ptr)
        }
        guard err == noErr else { throw CoreAudioError(err, L("Eigenschaft lesen")) }
        return value
    }

    /// Liest einen Wert mit Qualifier (z. B. PID -> Prozessobjekt).
    func read<T, Q>(_ selector: AudioObjectPropertySelector, qualifier: Q, initial: T) throws -> T {
        var addr = address(selector)
        var q = qualifier
        var size = UInt32(MemoryLayout<T>.size)
        var value = initial
        let err = withUnsafeMutablePointer(to: &q) { qp in
            withUnsafeMutablePointer(to: &value) { vp in
                AudioObjectGetPropertyData(self, &addr, UInt32(MemoryLayout<Q>.size), qp, &size, vp)
            }
        }
        guard err == noErr else { throw CoreAudioError(err, L("Eigenschaft lesen")) }
        return value
    }

    /// Liest eine CFString-Eigenschaft.
    func readString(_ selector: AudioObjectPropertySelector) throws -> String {
        var addr = address(selector)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>? = nil
        let err = withUnsafeMutablePointer(to: &value) { ptr in
            AudioObjectGetPropertyData(self, &addr, 0, nil, &size, ptr)
        }
        guard err == noErr, let str = value else { throw CoreAudioError(err, L("Text lesen")) }
        return str.takeRetainedValue() as String
    }

    /// Liest eine Liste von AudioObjectIDs.
    func readIDs(_ selector: AudioObjectPropertySelector) throws -> [AudioObjectID] {
        var addr = address(selector)
        var size: UInt32 = 0
        var err = AudioObjectGetPropertyDataSize(self, &addr, 0, nil, &size)
        guard err == noErr else { throw CoreAudioError(err, L("Listengröße lesen")) }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        guard count > 0 else { return [] }
        var ids = [AudioObjectID](repeating: .unknown, count: count)
        err = AudioObjectGetPropertyData(self, &addr, 0, nil, &size, &ids)
        guard err == noErr else { throw CoreAudioError(err, L("Liste lesen")) }
        return ids
    }
}

// MARK: - Geräte & Prozesse

enum AudioSystem {
    static func defaultOutputDevice() throws -> AudioDeviceID {
        let id: AudioDeviceID = try AudioObjectID.system.read(kAudioHardwarePropertyDefaultOutputDevice, initial: .unknown)
        guard id != .unknown else { throw VolumizerError(L("Kein Ausgabegerät gefunden.")) }
        return id
    }

    static func deviceUID(_ device: AudioDeviceID) throws -> String {
        try device.readString(kAudioDevicePropertyDeviceUID)
    }

    static func deviceName(_ device: AudioDeviceID) -> String {
        (try? device.readString(kAudioObjectPropertyName)) ?? L("Ausgabegerät")
    }

    static func sampleRate(_ device: AudioDeviceID) -> Double {
        (try? device.read(kAudioDevicePropertyNominalSampleRate, initial: Float64(48_000))) ?? 48_000
    }

    /// Audio-Prozessobjekt der eigenen App (damit wir uns selbst nicht abgreifen).
    static func ownProcessObject() -> AudioObjectID? {
        let obj: AudioObjectID? = try? AudioObjectID.system.read(
            kAudioHardwarePropertyTranslatePIDToProcessObject, qualifier: getpid(), initial: AudioObjectID.unknown)
        return (obj == nil || obj == .unknown) ? nil : obj
    }
}

/// Eine App, die gerade (oder kürzlich) Ton erzeugt. Browser spielen Ton oft über
/// Hilfsprozesse ab (Safari: com.apple.WebKit.GPU, Chrome: …helper) – die fassen wir zusammen.
struct AudioApp: Identifiable, Hashable {
    let id: String            // Bundle-ID der Haupt-App
    let name: String
    let processObjects: [AudioObjectID]
    let isPlaying: Bool
}

enum AudioProcessList {
    static func current() -> [AudioApp] {
        guard let objects = try? AudioObjectID.system.readIDs(kAudioHardwarePropertyProcessObjectList) else { return [] }
        let own = AudioSystem.ownProcessObject()
        let running = NSWorkspace.shared.runningApplications

        struct Entry { var name: String; var objects: [AudioObjectID]; var playing: Bool }
        var groups: [String: Entry] = [:]

        for obj in objects where obj != own {
            let pid: pid_t = (try? obj.read(kAudioProcessPropertyPID, initial: pid_t(-1))) ?? -1
            let bundle = (try? obj.readString(kAudioProcessPropertyBundleID)) ?? ""
            let playing: UInt32 = (try? obj.read(kAudioProcessPropertyIsRunningOutput, initial: UInt32(0))) ?? 0

            let (key, name) = resolveOwner(bundleID: bundle, pid: pid, running: running)
            guard !key.isEmpty else { continue }
            var entry = groups[key] ?? Entry(name: name, objects: [], playing: false)
            entry.objects.append(obj)
            entry.playing = entry.playing || playing != 0
            groups[key] = entry
        }

        return groups
            .map { AudioApp(id: $0.key, name: $0.value.name, processObjects: $0.value.objects, isPlaying: $0.value.playing) }
            .sorted { ($0.isPlaying ? 0 : 1, $0.name.lowercased()) < ($1.isPlaying ? 0 : 1, $1.name.lowercased()) }
    }

    /// Ordnet einen Audio-Prozess der sichtbaren App zu.
    private static func resolveOwner(bundleID: String, pid: pid_t, running: [NSRunningApplication]) -> (String, String) {
        // Safari & andere WebKit-Apps spielen Ton im WebKit-GPU-Prozess ab.
        if bundleID.hasPrefix("com.apple.WebKit") {
            return ("com.apple.Safari", "Safari")
        }
        // Längste passende Bundle-ID einer laufenden App (z. B. com.google.Chrome.helper -> com.google.Chrome).
        let match = running
            .filter { app in
                guard let b = app.bundleIdentifier, !b.isEmpty else { return false }
                return bundleID == b || bundleID.hasPrefix(b + ".")
            }
            .max { ($0.bundleIdentifier?.count ?? 0) < ($1.bundleIdentifier?.count ?? 0) }
        if let app = match, let b = app.bundleIdentifier {
            return (b, app.localizedName ?? b)
        }
        if pid > 0, let app = NSRunningApplication(processIdentifier: pid) {
            let b = app.bundleIdentifier ?? bundleID
            return (b.isEmpty ? "pid.\(pid)" : b, app.localizedName ?? b)
        }
        return (bundleID, bundleID)
    }
}

// MARK: - Mac-Lautstärke (für die Fernbedienung)

extension AudioSystem {
    private static func volumeAddress() -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                   mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    /// Lautstärke des aktuellen Ausgabegeräts (0…1), nil wenn es keine hat (z. B. manche HDMI-Geräte).
    static func systemVolume() -> Double? {
        guard let device = try? defaultOutputDevice() else { return nil }
        var addr = volumeAddress()
        guard AudioObjectHasProperty(device, &addr) else { return nil }
        var volume: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &volume) == noErr else { return nil }
        return Double(volume)
    }

    static func setSystemVolume(_ value: Double) {
        guard let device = try? defaultOutputDevice() else { return }
        var addr = volumeAddress()
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(device, &addr),
              AudioObjectIsPropertySettable(device, &addr, &settable) == noErr,
              settable.boolValue else { return }
        var volume = Float32(min(max(value, 0), 1))
        AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &volume)
    }

    /// Gerätename des Macs, z. B. „Jays MacBook Pro“.
    static func computerName() -> String {
        Host.current().localizedName ?? "Mac"
    }
}

import Foundation
import CoreAudio
import AudioToolbox

/// Woher der Ton kommt.
enum AudioSource: Hashable {
    case wholeSystem                     // gesamter Mac-Ton (empfohlen)
    case app(AudioApp)                   // nur eine App (z. B. Safari, Chrome, Prime Video)
}

/// Greift Ton per Core Audio Process Tap ab (macOS 14.2+), schaltet das Original stumm,
/// bearbeitet ihn und spielt ihn auf dem aktuellen Ausgabegerät wieder ab.
///
///   App/System-Ton ──► Process Tap (Original stumm) ──► Aggregate Device
///                                                         │ Eingang: Tap
///                                                         │ Ausgang: Lautsprecher/Kopfhörer
///                                                         ▼
///                                                    IOProc → Processor
final class AudioEngine {
    let shared = SharedState()
    private lazy var processor = Processor(shared: shared)
    private lazy var sceneAnalyzer = SceneAnalyzer(shared: shared, ring: shared.sceneRing)

    private var tapID = AudioObjectID.unknown
    private var aggregateID = AudioObjectID.unknown
    private var ioProcID: AudioDeviceIOProcID?
    private let ioQueue = DispatchQueue(label: "volumizer.audio", qos: .userInteractive)

    private(set) var isRunning = false
    private(set) var outputDeviceName = ""
    private var source: AudioSource = .wholeSystem
    private var deviceListener: AudioObjectPropertyListenerBlock?

    /// Wird aufgerufen, wenn sich das Ausgabegerät ändert und neu gestartet wurde (oder ein Fehler auftrat).
    var onStateChange: ((Error?) -> Void)?

    /// laya-Experiment: Samples der Szenen-Erkennung abgreifen (nicht Echtzeit).
    func setSceneSampleTap(_ tap: ((UnsafePointer<Float>, Int, Double, SceneInfo) -> Void)?) {
        sceneAnalyzer.setSampleTap(tap)
    }

    // MARK: Start / Stop

    func start(source: AudioSource) throws {
        stop()
        self.source = source
        do {
            try createTap(for: source)
            try createAggregate()
            try startIO()
            sceneAnalyzer.start(sampleRate: AudioSystem.sampleRate(aggregateID))
            isRunning = true
            installDeviceListener()
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        sceneAnalyzer.stop()
        if let proc = ioProcID, aggregateID != .unknown {
            AudioDeviceStop(aggregateID, proc)
            AudioDeviceDestroyIOProcID(aggregateID, proc)
        }
        ioProcID = nil
        if aggregateID != .unknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = .unknown
        }
        if tapID != .unknown {
            AudioHardwareDestroyProcessTap(tapID)   // ab hier ist das Original wieder hörbar
            tapID = .unknown
        }
        removeDeviceListener()
        isRunning = false
    }

    deinit { stop() }

    // MARK: Schritte

    private var tapUID = ""

    private func createTap(for source: AudioSource) throws {
        let description: CATapDescription
        switch source {
        case .wholeSystem:
            // Alles außer uns selbst – sonst würden wir unseren eigenen Ausgang wieder abgreifen.
            let exclude = AudioSystem.ownProcessObject().map { [$0] } ?? []
            description = CATapDescription(stereoGlobalTapButExcludeProcesses: exclude)
        case .app(let app):
            guard !app.processObjects.isEmpty else { throw VolumizerError("\(app.name) spielt gerade keinen Ton.") }
            description = CATapDescription(stereoMixdownOfProcesses: app.processObjects)
        }
        // Original stumm schalten, solange wir abgreifen – wir spielen die bearbeitete Version ab.
        description.muteBehavior = .mutedWhenTapped
        tapUID = description.uuid.uuidString

        var newTap = AudioObjectID.unknown
        let err = AudioHardwareCreateProcessTap(description, &newTap)
        guard err == noErr, newTap != .unknown else {
            throw CoreAudioError(err, "Ton-Abgriff (Process Tap) erstellen – Berechtigung „Audioaufnahme“ erteilt?")
        }
        tapID = newTap
    }

    private func createAggregate() throws {
        let output = try AudioSystem.defaultOutputDevice()
        let outputUID = try AudioSystem.deviceUID(output)
        outputDeviceName = AudioSystem.deviceName(output)

        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Volumizer",
            kAudioAggregateDeviceUIDKey: "volumizer.aggregate." + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,        // taucht nicht in den Systemeinstellungen auf
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: outputUID]
            ],
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapDriftCompensationKey: true,
                 kAudioSubTapUIDKey: tapUID]
            ]
        ]

        var newAggregate = AudioObjectID.unknown
        let err = AudioHardwareCreateAggregateDevice(description as CFDictionary, &newAggregate)
        guard err == noErr, newAggregate != .unknown else {
            throw CoreAudioError(err, "Aggregate Device erstellen")
        }
        aggregateID = newAggregate
        processor.setSampleRate(AudioSystem.sampleRate(newAggregate))
    }

    private func startIO() throws {
        let processor = self.processor
        var procID: AudioDeviceIOProcID?
        var err = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, ioQueue) { _, inInput, _, outOutput, _ in
            processor.process(input: inInput, output: outOutput)
        }
        guard err == noErr, let proc = procID else { throw CoreAudioError(err, "Audio-Callback anlegen") }
        ioProcID = proc

        err = AudioDeviceStart(aggregateID, proc)
        guard err == noErr else { throw CoreAudioError(err, "Audio starten") }
    }

    // MARK: Ausgabegerät wechselt (z. B. AirPods verbunden) → neu aufbauen

    private var defaultOutputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)

    private func installDeviceListener() {
        guard deviceListener == nil else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard let self, self.isRunning else { return }
                let source = self.source
                do {
                    try self.start(source: source)
                    self.onStateChange?(nil)
                } catch {
                    self.onStateChange?(error)
                }
            }
        }
        deviceListener = block
        AudioObjectAddPropertyListenerBlock(.system, &defaultOutputAddress, DispatchQueue.main, block)
    }

    private func removeDeviceListener() {
        guard let block = deviceListener else { return }
        AudioObjectRemovePropertyListenerBlock(.system, &defaultOutputAddress, DispatchQueue.main, block)
        deviceListener = nil
    }
}

// Offline-Test der Lautheitsregelung: Dialog → Action → Dialog → stumme laute Werbung → leiser Dialog → Musik.
// Nutzt den echten Apple-Klassifizierer. Aufruf: siehe tests/run.sh
import Foundation
import AVFoundation
import SoundAnalysis

final class Obs: NSObject, SNResultsObserving {
    let shared: SharedState
    init(_ s: SharedState) { shared = s }
    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let r = result as? SNClassificationResult else { return }
        func c(_ id: String) -> Float { Float(r.classification(forIdentifier: id)?.confidence ?? 0) }
        shared.scene.pointee = SceneInfo(speech: max(c("speech"), 0.6 * c("shout")), music: max(c("music"), c("singing")),
            action: max(c("gunshot_gunfire"), c("artillery_fire"), c("boom"), c("fireworks"), c("firecracker"), 0.7 * c("screaming")), valid: 1)
    }
}
func load(_ path: String) -> [Float] {
    let f = try! AVAudioFile(forReading: URL(fileURLWithPath: path))
    let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
    try! f.read(into: b)
    return Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))
}
func db(_ x: ArraySlice<Float>) -> Float { 10 * log10f(x.reduce(0) { $0 + $1 * $1 } / Float(max(x.count, 1)) + 1e-12) }
func scaled(_ x: [Float], to target: Float) -> [Float] { let g = powf(10, (target - db(x[...])) / 20); return x.map { max(-1, min(1, $0 * g)) } }
func cut(_ x: [Float], _ s: Double) -> [Float] { let n = Int(s * 48000); return (0..<n).map { x[$0 % x.count] } }
var seed: UInt64 = 7
func rnd() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(seed >> 40) / Float(1 << 23) - 1 }

@main struct T { static func main() {
    let fs: Float = 48000
    let speech = load(CommandLine.arguments[1])
    var guns = [Float](repeating: 0, count: 12 * 48000)
    for k in 0..<60 { let s = k * 9600; var lp: Float = 0
        for i in 0..<9000 where s + i < guns.count { let n = rnd(); lp += 0.15 * (n - lp); guns[s + i] += (n * 0.5 * expf(-Float(i) / 900) + lp * 2 * expf(-Float(i) / 3500)) } }
    var music = [Float](repeating: 0, count: 12 * 48000)
    for i in 0..<music.count { let t = Float(i) / fs; let root: Float = [220, 174.6, 261.6, 196][Int(t * 0.5) % 4]
        for m: Float in [1, 1.26, 1.5, 2] { music[i] += sinf(2 * .pi * root * m * t) + 0.4 * sinf(4 * .pi * root * m * t) }
        music[i] *= 0.6 + 0.4 * expf(-4 * (t * 2).truncatingRemainder(dividingBy: 1)) }
    let parts: [(String, [Float], Bool)] = [
        ("Dialog", scaled(cut(speech, 20), to: -28), false), ("Action", scaled(guns, to: -12), false),
        ("Dialog danach", scaled(cut(speech, 14), to: -28), false), ("Werbung (stumm)", scaled(cut(speech, 20), to: -12), true),
        ("Dialog nach Werbung", scaled(cut(speech, 14), to: -28), false), ("Musik", scaled(music, to: -16), false)]
    let sh = SharedState(); let p = Processor(shared: sh); p.setSampleRate(48000)
    sh.params.pointee.nightMode = 0.5; sh.params.pointee.dialogBoostDB = 5.7; sh.params.pointee.adDuckDB = 2.2   // Jays Werte
    let fmt = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
    let an = SNAudioStreamAnalyzer(format: fmt); let obs = Obs(sh)
    let rq = try! SNClassifySoundRequest(classifierIdentifier: .version1); rq.windowDuration = CMTime(seconds: 1.5, preferredTimescale: 48000); rq.overlapFactor = 0.75
    try! an.add(rq, withObserver: obs)
    let N = 512; var out: [Float] = []; var pos: AVAudioFramePosition = 0
    let inp = UnsafeMutablePointer<Float>.allocate(capacity: 2 * N), oup = UnsafeMutablePointer<Float>.allocate(capacity: 2 * N)
    let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 512)!; buf.frameLength = 512
    var marks: [(String, Int, Int)] = []
    for (name, x, ad) in parts {
        let start = out.count
        for k in 0..<(x.count / N) {
            sh.params.pointee.browserAd = ad ? 1 : 0
            for i in 0..<N { let v = x[k * N + i]; inp[2 * i] = v; inp[2 * i + 1] = v; buf.floatChannelData![0][i] = v }
            an.analyze(buf, atAudioFramePosition: pos); pos += 512
            var il = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(8 * N), mData: inp))
            var ol = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(8 * N), mData: oup))
            p.process(input: &il, output: &ol)
            for i in 0..<N { out.append(oup[2 * i]) }
        }
        marks.append((name, start, out.count))
    }
    func seg(_ i: Int, _ a: Double, _ b: Double) -> ArraySlice<Float> { let s = marks[i].1; return out[(s + Int(a * 48000))..<min(s + Int(b * 48000), marks[i].2)] }
    let ref = db(seg(0, 10, 20))
    for (i, m) in marks.enumerated() {
        let peak = out[m.1..<m.2].map(abs).max()!; let clipped = out[m.1..<m.2].filter { abs($0) >= 0.7079 }.count
        print(String(format: "%@: Anfang(0-3 s) %+.1f dB, danach %+.1f dB ggü. Dialog; Spitze %.1f dBFS, hart gekappt %d", m.0.padding(toLength: 20, withPad: " ", startingAt: 0),
            db(seg(i, 0, 3)) - ref, db(seg(i, 3, 99)) - ref, 20 * log10f(peak + 1e-9), clipped))
    }
    print(String(format: "Dialog absolut %.1f dBFS", ref))
    if CommandLine.arguments.contains("--check") {
        let ok = abs(db(seg(2, 0, 3)) - ref) < 4.5 && abs(db(seg(4, 0.8, 4)) - ref) < 3 && db(seg(1, 0, 12)) - ref < 0
            && db(seg(3, 1, 20)) < -80 && db(seg(5, 1, 12)) - ref < 1
        print(ok ? "OK" : "FEHLER"); exit(ok ? 0 : 1)
    }
} }

// Spielt gespeicherte Fingerabdrücke (Arg 1) noch einmal ab und prüft die Regeln für Wiederholungen.
import Foundation
typealias H = FingerprintExtractor.Hash
func clock(_ t: Double) -> String { let f = DateFormatter(); f.dateFormat = "dd. HH:mm:ss"; return f.string(from: Date(timeIntervalSince1970: t)) }
/// Zusammenhängende Hashes abspielen. Ergebnis: Sekunden mit Wert 1 bzw. 0,5.
func play(_ hs: [H], store: FingerprintStore, base: Double, label: String = "", learn: Bool = true) -> (ad: [(Double, Double)], unsure: Double) {
    let t = RepeatTracker(store: store); var i = 0, recent: [H] = [], clip: [H] = [], clipStart = hs.first?.frame ?? 0
    var ads: [(Double, Double)] = [], unsure = 0.0, frame = clipStart
    while i < hs.count {
        frame += 16
        while i < hs.count && hs[i].frame < frame { recent.append(hs[i]); clip.append(hs[i]); i += 1 }
        recent.removeAll { $0.frame < frame - 250 }
        let now = base + Double(frame) / 31.25
        let s = t.step(recent: recent, frame: frame, now: now)
        if s >= 0.85 { if let l = ads.last, now - l.1 < 0.8 { ads[ads.count - 1].1 = now } else { ads.append((now, now)) } } else if s > 0 { unsure += 0.512 }
        if learn && frame - clipStart >= 352 {
            store.add(hashes: clip.filter { $0.frame < clipStart + 312 }, startFrame: clipStart, adHint: 0, isAd: false, now: now)
            clip.removeAll { $0.frame < clipStart + 312 }; clipStart += 312
        }
    }
    return (ads, unsure)
}
var rng = SystemRandomNumberGenerator()
/// Künstlicher Ton: 40 Hashes/s, zufällig, aber wiederholbar gespeichert.
func sound(_ sec: Double) -> [H] { (0..<Int(sec * 40)).map { H(value: UInt32.random(in: 0..<2_000_000, using: &rng), frame: Int(Double($0) / 40 * 31.25)) } }
func join(_ parts: [[H]]) -> [H] { var o = 0, r: [H] = []; for p in parts { r += p.map { H(value: $0.value, frame: $0.frame + o) }; o += (p.last?.frame ?? 0) + 1 }; return r }
@main struct T { static func main() {
    var bad = 0
    func expect(_ n: String, _ r: [(Double, Double)], _ want: (Double) -> Bool) { let s = r.reduce(0) { $0 + $1.1 - $1.0 }; let ok = want(s); if !ok { bad += 1 }
        print(ok ? "OK    " : "FEHLER", n, r.map { String(format: "%.1f–%.1f s", $0.0, $0.1) }) }
    let a = sound(20), b = sound(30), c = sound(20), intro = sound(40), film = sound(400), film2 = sound(400)
    expect("Spot läuft erst zum zweiten Mal: unsicher, bleibt an", play(join([film, a, film2, b, a, sound(60)].map { $0 }) , store: FingerprintStore(), base: 0).ad) { $0 == 0 }
    expect("Block: Spots a,b liefen einzeln, jetzt a+b (870–920 s)", play(join([film, b, film2, a, sound(300), a, b, sound(60)]), store: FingerprintStore(), base: 0).ad) { $0 > 20 && $0 < 40 }
    expect("Serien-Intro zum zweiten Mal", play(join([intro, film, film2, intro, sound(60)]), store: FingerprintStore(), base: 0).ad) { $0 == 0 }
    expect("Zurückgespult (5 min noch einmal)", play(join([film, film2, film2, sound(30)]), store: FingerprintStore(), base: 0).ad) { $0 == 0 }
    _ = c
    if CommandLine.arguments.count > 1, let d = try? Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])) {
        let src = FingerprintStore(); src.load(d)
        print("Gespeichert:", src.clips.count, "als Werbung übernommen:", src.adClipCount)
        for s in Set(src.clips.values.map(\.session)) {
            let cs = src.clips.values.filter { $0.session == s }.sorted { $0.startFrame < $1.startFrame }
            // Abspielzeit: frameweise; Lücken im Ton (Pause) werden stückweise abgespielt
            guard cs.count > 100 else { continue }
            let hs = cs.flatMap { c in zip(c.hashes, c.times).map { H(value: $0, frame: Int($1)) } }.sorted { $0.frame < $1.frame }
            let base = cs.last!.created - Double(cs.last!.startFrame + 352) / 31.25
            let r = play(hs, store: FingerprintStore(), base: base)
            print("Abend: \(cs.count) Abschnitte, unsicher \(Int(r.unsure)) s, stumm:", r.ad.map { "\(clock($0.0)) \(Int($0.1 - $0.0 + 1)) s" })
        }
    }
    exit(bad == 0 ? 0 : 1)
} }

# Volumizer

**Ziel:** Abends entspannt einen Film schauen, ohne ständig an der Lautstärke zu drehen.

Volumizer ist eine Menüleisten-App für den Mac und macht genau drei Dinge, egal ob der Film in Netflix, Prime Video, YouTube oder einem Player läuft:

1. **Action leiser:** Schüsse, Explosionen und Kampfszenen werden innerhalb von Millisekunden gedämpft. Eine Szenen-Erkennung (Apple SoundAnalysis, läuft auf dem Mac) erkennt Action und dämpft dann zusätzlich.
2. **Dialoge lauter:** Der Sprachbereich wird nur dann angehoben, wenn wirklich gesprochen wird. Musik und Geräusche werden nicht mit lauter.
3. **Werbung stumm:** Bei Werbung wird der Ton stumm geschaltet und danach automatisch wieder eingeschaltet. Die Werbung meldet die Chrome-Erweiterung (`browser-extension/`, YouTube/Prime/Netflix) exakt. Ohne Erweiterung erkennt die App Werbespots am Ton-Fingerabdruck (ab dem zweiten Mal) und an den Medien-Infos von macOS; stumm geschaltet wird erst bei sicherer Erkennung (≥ 85 %), sonst nur leiser geregelt.

Alles andere (laya-Experiment, Transparent-Modus, A/B-Vergleich, Feinregler) steckt hinter dem **Debug**-Schalter unten im Menü und ist standardmäßig aus.

Schnellstart ohne Xcode: `./build-mac.sh && open build/Volumizer.app`

Dazu gibt es eine **iPhone-Fernbedienung** (Ein/Aus, Modus, Mac-Lautstärke), die den Mac automatisch im WLAN findet.

Voraussetzungen: **macOS 14.2 oder neuer**, Xcode 15.2 oder neuer und für die Fernbedienung **iOS 17 oder neuer**.

---

## Einrichten

### Variante A: mit XcodeGen (empfohlen)

```bash
brew install xcodegen
cd Volumizer
xcodegen
open Volumizer.xcodeproj
```

Danach in Xcode oben das Schema **Volumizer** wählen und **Run** (⌘R) drücken. Oben in der Menüleiste erscheint ein Lautsprecher-Symbol.

Für die Fernbedienung das Schema **VolumizerRemote** wählen:

- **Im Simulator:** Simulator auswählen und ⌘R drücken. Der Simulator findet die Mac-App auf demselben Rechner. Das ist der schnellste Test.
- **Auf dem iPhone:** iPhone per Kabel anschließen und als Ziel auswählen. Unter **Target VolumizerRemote → Signing & Capabilities** dein Apple-Konto als Team wählen (ein kostenloses Konto reicht, die App läuft dann 7 Tage). Beim ersten Start auf dem iPhone unter **Einstellungen → Datenschutz & Sicherheit → Entwicklermodus** einschalten und der App vertrauen.

### Variante B: ohne XcodeGen

1. In Xcode: **File → New → Project → macOS → App**. Name „Volumizer“, Interface „SwiftUI“, Language „Swift“.
2. Die automatisch erzeugten `ContentView.swift` und `VolumizerApp.swift` löschen.
3. Alle `.swift`-Dateien aus dem Ordner `Volumizer/` ins Projekt ziehen.
4. Unter **Target → General**: Minimum Deployment auf **macOS 14.2** setzen.
5. Unter **Target → Signing & Capabilities**: **App Sandbox entfernen** (das Minus-Symbol bei „App Sandbox“).
6. Unter **Target → Info** zwei Einträge hinzufügen:
   - `Privacy - Audio Capture Usage Description` (`NSAudioCaptureUsageDescription`) mit einem kurzen Text
   - `Application is agent (UIElement)` (`LSUIElement`) = `YES`, damit kein Dock-Symbol erscheint
7. `RemoteServer.swift` und `Shared/RemoteProtocol.swift` gehören ebenfalls zum Mac-Target.
8. Für das iPhone: **File → New → Target → iOS → App** (Name „VolumizerRemote“, ab iOS 17). Die erzeugten Swift-Dateien löschen. Die Dateien aus `VolumizerRemote/` sowie `Shared/RemoteProtocol.swift` diesem Target zuordnen. Unter **Info** diese Einträge hinzufügen:
   - `NSLocalNetworkUsageDescription` mit einem kurzen Text
   - `NSBonjourServices` als Array mit `_volumizer._tcp`

   Dieselben zwei Einträge kommen auch ins Mac-Target.

## Erster Start

1. Schalter oben rechts im Menü einschalten.
2. macOS fragt nach der Berechtigung, **Systemaudio aufzunehmen**. Erlauben.
   Falls keine Abfrage kommt: **Systemeinstellungen → Datenschutz & Sicherheit → Bildschirm- & Systemaudioaufnahme**, dort unter „Nur Systemaudioaufnahme“ Volumizer aktivieren.
3. Film starten. Mit dem **A/B-Schalter** hörst du den Unterschied.

**iPhone verbinden:** Mac-App starten und die iPhone-App öffnen. Den Zugriff aufs **lokale Netzwerk** erlauben. Läuft im WLAN nur ein Mac mit Volumizer, verbindet sich das iPhone automatisch, sonst wählst du ihn aus. Danach merkt sich die App den Mac. Auf dem Mac fragt macOS eventuell auch nach dem lokalen Netzwerk. Auch hier erlauben.

**Quelle:** „Gesamter Mac-Ton“ ist die zuverlässigste Einstellung. Im App-Modus wird nur eine App bearbeitet. Browser spielen Ton über Hilfsprozesse ab, die Volumizer automatisch zuordnet (Safari → WebKit, Chrome → Helper). Neue Hilfsprozesse, die erst nach dem Start entstehen, werden aber nicht erfasst. Dann einfach aus- und wieder einschalten.

**Voreinstellungen:**

| | Dialog | Ballerszenen | Laute Abschnitte |
|---|---|---|---|
| Film | +4 dB | 50 % | −6 dB |
| Nacht | +6 dB | 90 % | −10 dB |
| Nur Dialog | +9 dB | 70 % | −6 dB |

---

## So funktioniert es

```
App-/System-Ton ──► Process Tap (Original wird stumm geschaltet)
                         │
                         ▼
                  Aggregate Device  ── Eingang: Tap, Ausgang: Lautsprecher/Kopfhörer
                         │
                         ▼
   IOProc → Dialog-EQ → Ausgleich + Werbe-Wächter → Kompressor → Limiter → Ausgang
```

| Datei | Inhalt |
|---|---|
| `AudioEngine.swift` | Process Tap, Aggregate Device und Audio-Callback. Baut bei Gerätewechsel (z. B. AirPods) automatisch neu auf. |
| `DSP.swift` | Die gesamte Klangbearbeitung, ohne Allokationen oder Locks im Audio-Thread |
| `CoreAudioUtils.swift` | Helfer zum Lesen von Core-Audio-Eigenschaften und Liste der Apps, die Ton abspielen |
| `AppModel.swift` | Zustand, gespeicherte Einstellungen, Voreinstellungen, Pegelanzeige |
| `MenuView.swift`, `VolumizerApp.swift` | Menüleisten-Oberfläche (SwiftUI `MenuBarExtra`) |
| `RemoteServer.swift` | Bietet die Fernbedienung im WLAN an (Bonjour `_volumizer._tcp`, TCP) |
| `Shared/RemoteProtocol.swift` | Gemeinsam für Mac und iPhone: Voreinstellungen, Zustand, Befehle (eine JSON-Zeile pro Nachricht) |
| `VolumizerRemote/RemoteClient.swift` | iPhone: findet den Mac, verbindet sich automatisch neu, schickt Befehle |
| `VolumizerRemote/ContentView.swift` | iPhone-Oberfläche: Ein/Aus, Modi, Lautstärke, Feineinstellung, Live-Pegel |

### Fernbedienung: Ablauf

```
iPhone ──Bonjour-Suche──► findet „Jays MacBook Pro“ (_volumizer._tcp)
iPhone ──TCP──► Mac: {"preset":"Nacht"}            (nur geänderte Felder)
Mac ──TCP──► iPhone: {"isRunning":true,"dialogBoost":6,…,"outputDB":-18.2}
                     (sofort nach jeder Änderung + 4× pro Sekunde für die Pegel)
```

Während du einen Regler bewegst, ignoriert das iPhone für 1 s die Werte vom Mac, damit der Regler nicht zurückspringt.

### Abstimmung (getestet in einer Simulation)

Für die Simulation wurde die DSP-Kette nachgebaut und mit synthetischem Ton gefüttert: Dialog −26 dBFS, Action +12 dB lauter, Werbung +14 dB lauter. Ergebnis mit Voreinstellung „Film“:

| Abschnitt | Eingang | Ausgang |
|---|---|---|
| Dialog | −26 dB | −20,5 dB |
| Action | −14 dB | −21,4 dB (leiser als Dialog) |
| Werbung | −12 dB | −23,5 dB (leiser als Dialog) |

Bekannter Kompromiss: Zu Beginn einer Werbung ist es etwa 2 bis 3 s noch etwas lauter. Nach dem Ende ist der Dialog etwa 3 s etwas leiser, bis der Ausgleich wieder hochgeregelt hat. Die Zeitkonstanten stehen in `Processor.setSampleRate()` und lassen sich dort anpassen.

---

## Bekannte Grenzen und Fehlersuche

- **Kein Ton nach dem Einschalten:** Die Berechtigung fehlt (siehe oben), oder die Quelle schützt ihren Ton. Bei DRM-geschütztem Ton in einzelnen Browsern ist das ungetestet. Dann „Gesamter Mac-Ton“ oder einen anderen Browser probieren. Ausschalten gibt den Originalton sofort zurück.
- **Fehler „Process Tap erstellen“:** Das ist fast immer die fehlende Berechtigung. Unter Datenschutz Volumizer entfernen und neu hinzufügen, dann die App neu starten.
- **Action-Szenen werden als „lauter Abschnitt“ erkannt:** Das ist so gewollt, denn auch sie werden abgesenkt. Echte Werbeerkennung (z. B. über Stille-Lücken und Lautheitssprünge an Werbeblock-Grenzen) kommt in einer späteren Version.
- **iPhone findet den Mac nicht:** Prüfe, ob beide im selben WLAN sind, ob die Mac-App läuft und ob die iPhone-App das lokale Netzwerk nutzen darf (Einstellungen → Volumizer). Gäste-WLANs und manche Firmennetze blockieren Bonjour.
- **Keine Kopplung:** Jedes Gerät im selben WLAN mit der App könnte Volumizer steuern. Zu Hause ist das unkritisch. Ein Kopplungscode ist für später geplant.
- Der Code wurde ohne Mac geschrieben und noch nicht kompiliert. Falls Xcode Fehler meldet, schick sie mir einfach.

## Nächste Schritte (Ideen)

1. Echte Lautheitsmessung nach ITU-R BS.1770 (K-Filter) statt einfachem RMS
2. Werbeerkennung über Werbeblock-Muster (kurze Stille, Lautheitssprung, Stereobreite)
3. Start bei der Anmeldung (`SMAppService`) und Tastenkürzel zum Ein- und Ausschalten
4. Getrennte Profile pro App
5. Fernbedienung: Kopplungscode, Widget und Steuerung über den Sperrbildschirm (Live Activity), Apple-Watch-App

## Ohne Xcode bauen (nur Mac-App)

Wenn nur die Command Line Tools installiert sind:

```bash
./build-mac.sh && open build/Volumizer.app
```

Für die iPhone-App wird weiterhin Xcode benötigt.

## laya-Experiment (nur im Debug-Modus)

`tools/laya-sidecar/` enthält einen Python-Sidecar (venv mit Python 3.12 via `uv`, `pip install laya`).
Die App startet ihn, wenn im Menü „laya-Test (Debug-Anzeige)" an ist, und schickt alle ~6 s ein Mono-Fenster
plus die SoundAnalysis-Werte. laya hört nicht selbst: Whisper (`openai/whisper-small`, Deutsch) transkribiert,
dann beantwortet laya (vega 0.8B) die Frage „dialog / action / musik / werbung / ruhig". Nur Anzeige, steuert nichts.
Log: `~/Library/Logs/Volumizer-laya.log`. Neu einrichten:
`cd tools/laya-sidecar && uv venv --python 3.12 .venv && uv pip install --python .venv/bin/python laya`
Zusätzlich holt `FrameGrabber.swift` alle 3 s ein Standbild (ScreenCaptureKit, braucht die Erlaubnis
„Bildschirmaufnahme") und laya entscheidet ein zweites Mal mit Bild + Text („+ Bild“-Zeile). Ist das Bild schwarz
(DRM bei Netflix/Prime), wird das angezeigt und nur der Ton bewertet. Dafür: `uv pip install --python .venv/bin/python "laya[vision]"`.

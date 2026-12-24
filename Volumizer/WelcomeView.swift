import SwiftUI
import AppKit

/// Erster Start: zwei Schritte statt vieler Schalter. Steht im Menü, bis man „Los geht’s“ klickt.
struct WelcomeView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            BrandMark(size: 56)
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Zurücklehnen. Der Ton passt.")).font(.title2.bold())
                Text(L("Dialoge lauter, Action leiser, Werbung stumm. Einmal einrichten, dann einfach Filme schauen."))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            step(1, L("Ton erlauben"), done: model.isRunning,
                 L("macOS fragt gleich, ob Couchpegel den Ton des Macs aufnehmen darf. Das ist nötig, um ihn anzupassen. Es wird kein Ton gespeichert.")) {
                if model.isRunning {
                    Text(L("Eingeschaltet")).foregroundStyle(.green)
                    Button(L("Kein Ton? Erlaubnis prüfen")) { model.openAudioSettings() }
                } else {
                    Button(L("Couchpegel einschalten")) { model.start() }
                        .buttonStyle(.borderedProminent)
                }
            }
            if let error = model.errorMessage {
                NoticeBox(icon: "exclamationmark.triangle.fill", color: .red, text: error)
            }
            step(2, L("Werbung stumm schalten"), done: !model.liveBrowserTabs.isEmpty,
                 L("Dafür braucht Chrome eine kleine Erweiterung. Öffne in Chrome chrome://extensions, schalte oben rechts den Entwicklermodus ein, klicke auf „Entpackte Erweiterung laden“ und wähle den Ordner, den „Ordner zeigen“ öffnet. Öffne dann Netflix, Prime Video oder YouTube.")) {
                if model.liveBrowserTabs.isEmpty {
                    Button(L("Adresse kopieren")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString("chrome://extensions", forType: .string)
                    }
                    if model.browserExtensionFolder != nil {
                        Button(L("Ordner zeigen")) { model.showBrowserExtensionFolder() }
                    }
                } else {
                    Text(L("Chrome ist verbunden")).foregroundStyle(.green)
                }
            }
            Divider()
            HStack {
                Text(L("Schritt 2 geht auch später."))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(L("Los geht’s")) { model.welcomeDone = true }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.isRunning)
            }
        }
    }

    private func step<Actions: View>(_ n: Int, _ title: String, done: Bool, _ text: String,
                                     @ViewBuilder actions: () -> Actions) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(n).circle")
                .font(.title2).foregroundStyle(done ? Color.green : Brand.accent)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.callout.bold())
                Text(text).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack { actions() }.font(.caption).controlSize(.small)
            }
        }
    }
}

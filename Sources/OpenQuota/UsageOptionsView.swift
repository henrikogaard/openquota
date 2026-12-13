#if os(macOS)
import SwiftUI
import OpenQuotaCore

struct UsageOptionsView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var sync: URL?
    @State private var imports: URL?
    @State private var name: String

    init(model: AppModel) {
        self.model = model
        _sync = State(initialValue: model.usageSyncFolder)
        _imports = State(initialValue: model.usageImportFolder)
        _name = State(initialValue: model.usageDeviceName)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L("Sources & sync", "Kilder og synkronisering")).font(.title2.bold())
            if !model.spendEnabled {
                Text(L("Enable local usage in General to start imports and sync.",
                       "Aktiver lokal bruk under Generelt for å starte import og synkronisering."))
                    .foregroundStyle(.orange)
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Label(L("Sync with iCloud Drive", "Synkroniser med iCloud Drive"), systemImage: "icloud")
                        .font(.headline)
                    Text(L("Choose the same private iCloud Drive folder on each Mac. Usage combines the last 90 days. Requests seen on several Macs count once under Multiple Macs.",
                           "Velg samme private iCloud Drive-mappe på hver Mac. Bruk viser de siste 90 dagene samlet. Forespørsler fra flere Macer telles én gang under Flere Macer."))
                    folder($sync)
                    if sync != nil {
                        TextField(L("Mac label", "Navn på Mac"), text: $name, prompt: Text(L("Automatic", "Automatisk")))
                            .textFieldStyle(.roundedBorder)
                    }
                    Text(L("Anyone with folder access can read the label, model IDs, times, token counts, costs, speed settings and fingerprints of requests, sessions and sources. Prompts and sign-in details stay private. Turning sync off leaves existing files in the folder.",
                           "Alle med tilgang kan lese maskinnavn, modell-ID-er, tidspunkt, tokenantall, kostnader, hastighetsvalg og fingeravtrykk av forespørsler, økter og kilder. Ledetekster og pålogging deles ikke. Filene blir liggende når du slår av synkronisering."))
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(8)
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Label(L("Import requests", "Importer forespørsler"), systemImage: "square.and.arrow.down")
                        .font(.headline)
                    Text(L("Read provider JSONL exports from one folder. See Limits for filenames. Only import requests missing from local logs to avoid double counting.",
                           "Les JSONL-eksporter fra én mappe. Se Grenser for filnavn. Importer kun forespørsler som mangler i lokale logger for å unngå dobbelttelling."))
                    folder($imports)
                }.padding(8)
            }
            HStack {
                Spacer()
                Button(SpendCopy.cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Save", "Lagre")) {
                    model.configureUsage(imports: imports, sync: sync, name: name)
                    dismiss()
                }.disabled(model.isDemo).keyboardShortcut(.defaultAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(22).frame(width: 540)
    }

    private func folder(_ url: Binding<URL?>) -> some View {
        HStack {
            if let folder = url.wrappedValue {
                Text(folder.path).truncationMode(.middle).lineLimit(1).help(folder.path)
                Spacer()
                Button(L("Turn off", "Slå av")) { url.wrappedValue = nil }
            } else {
                Text(L("Off", "Av")).foregroundStyle(.secondary)
                Spacer()
            }
            Button(L("Choose folder…", "Velg mappe…")) {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.canCreateDirectories = true
                panel.directoryURL = url.wrappedValue
                if panel.runModal() == .OK { url.wrappedValue = panel.url }
            }.disabled(model.isDemo)
        }
    }
}
#endif

#if os(macOS)
import AppKit
import SwiftUI
import OpenQuotaCore

struct UsageOptionsView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var sync: URL?
    @State private var imports: URL?
    @State private var name: String
    @State private var includeHistory: Bool

    init(model: AppModel) {
        self.model = model
        _sync = State(initialValue: model.usageSyncFolder)
        _imports = State(initialValue: model.usageImportFolder)
        _name = State(initialValue: model.usageDeviceName)
        _includeHistory = State(initialValue: model.syncHistory)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(L("Sources & sync", "Kilder og synkronisering")).font(.title2.bold())
                    if !model.spendEnabled {
                        Text(L("Enable local usage in General to start imports and sync.",
                               "Aktiver lokal bruk under Generelt for å starte import og synkronisering."))
                            .foregroundStyle(.orange)
                    }
                    syncSettings
                    importSettings
                }.padding(20)
            }
            FormActions(primary: L("Save", "Lagre"), disabled: model.isDemo, action: {
                model.configureUsage(imports: imports, sync: sync, name: name, includeHistory: includeHistory)
                dismiss()
            }, cancel: { dismiss() })
        }
        .onChange(of: sync) { includeHistory = false }
        .frame(minWidth: 430, idealWidth: 560, maxWidth: 720, minHeight: 320, idealHeight: 540, maxHeight: 760)
    }

    private var syncSettings: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Label(L("Sync usage across Macs", "Synkroniser bruk mellom Macer"), systemImage: "arrow.triangle.2.circlepath")
                    .font(.headline)
                Text(L("Choose the same private folder on each Mac. Keep it available offline and use two-way sync. The default range is 90 days.",
                       "Velg samme private mappe på hver Mac. Hold mappen tilgjengelig uten nett og bruk toveis synkronisering. Standardperioden er 90 dager."))
                Text(L("In Jottacloud, use Sync. Backup only uploads files.",
                       "Bruk Synkronisering i Jottacloud. Sikkerhetskopiering laster bare opp filer."))
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    folder($sync)
                    Menu(L("Choose sync folder", "Velg synkmappe")) {
                        ForEach(UsageSyncProvider.allCases, id: \.self) { provider in
                            Button(provider.rawValue + "…") { chooseSyncFolder(provider) }
                        }
                        Divider()
                        Button(L("Custom folder…", "Annen mappe…")) { chooseSyncFolder(nil) }
                    }.fixedSize()
                }
                if sync != nil {
                    Toggle(L("Include history older than 90 days", "Ta med historikk eldre enn 90 dager"), isOn: $includeHistory)
                    Text(L("Enable on each Mac to keep matching request fingerprints and share all available usage. Older days without fingerprints share daily totals. Profile statistics stay on this Mac.",
                           "Slå på for hver Mac for å beholde fingeravtrykk og dele all tilgjengelig bruk. For eldre dager uten fingeravtrykk deles dagstall. Profilstatistikk blir på denne Macen."))
                        .font(.callout).foregroundStyle(.secondary)
                    LabeledContent(L("Mac label", "Navn på Mac")) {
                        TextField(L("Mac label", "Navn på Mac"), text: $name, prompt: Text(L("Automatic", "Automatisk")))
                            .labelsHidden().textFieldStyle(.roundedBorder)
                    }
                }
                Text(L("Anyone with folder access can read the label, model IDs, times, token counts, costs, speed settings and fingerprints of requests, sessions and sources. Prompts and sign-in details stay private. Turning sync off leaves existing files in the folder.",
                       "Alle med tilgang kan lese maskinnavn, modell-ID-er, tidspunkt, tokenantall, kostnader, hastighetsvalg og fingeravtrykk av forespørsler, økter og kilder. Ledetekster og pålogging deles ikke. Filene blir liggende når du slår av synkronisering."))
                    .font(.caption).foregroundStyle(.secondary)
                if sync != nil, sync == model.usageSyncFolder, model.spendEnabled { syncStatus }
            }.padding(8)
        }.disabled(model.isDemo)
    }

    private var syncStatus: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack {
                Text(L("Last local scan", "Siste lokale skanning"))
                Text(model.spend.scannedAt.map(timestamp) ?? L("No scan yet", "Ikke skannet ennå"))
                    .foregroundStyle(.secondary)
                Spacer()
                if model.spendScanning { ProgressView().controlSize(.small) }
                Button(L("Retry", "Prøv igjen")) { model.refreshUsage() }.disabled(model.spendScanning)
            }
            if model.syncProblems > 0 {
                Text(L("File errors (\(model.syncProblems)). Check folder access and make unreadable files available offline before retrying.",
                       "Filfeil (\(model.syncProblems)). Sjekk mappetilgangen og gjør filene tilgjengelige uten nett før du prøver igjen."))
                    .foregroundStyle(.orange)
            }
            Text(L("Last file received from each Mac", "Siste fil mottatt fra hver Mac"))
                .fontWeight(.medium)
            if model.syncReceived.isEmpty {
                Text(L("No files read from other Macs yet.", "Ingen filer lest fra andre Macer ennå."))
                    .foregroundStyle(.secondary)
            }
            ForEach(model.syncReceived.keys.sorted { $0.uuidString < $1.uuidString }, id: \.self) { id in
                if let date = model.syncReceived[id] {
                    LabeledContent(model.usageDeviceLabel(id)) {
                        if let count = model.syncMissing[id] {
                            Text(L("\(count) missing", "\(count) mangler")).foregroundStyle(.orange)
                        }
                        Text(timestamp(date))
                    }
                }
            }
            Text(L("Times show when this Mac saw a new or changed file. Check your sync app for transfer status.",
                   "Tidene viser når denne Macen oppdaget en ny eller endret fil. Sjekk overføringsstatus i synkroniseringsappen."))
                .font(.caption).foregroundStyle(.secondary)
            LabeledContent(L("Duplicates counted once under Multiple Macs",
                             "Duplikater telt én gang under Flere Macer"), value: String(model.syncDuplicates))
        }.font(.callout)
    }

    private func timestamp(_ date: Date) -> String {
        date.formatted(.dateTime.day().month().hour().minute().locale(Localized.appLocale))
    }

    private var importSettings: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Label(L("Import requests", "Importer forespørsler"), systemImage: "square.and.arrow.down")
                    .font(.headline)
                Text(L("Read provider JSONL exports from one folder. See Limits for filenames. Only import requests missing from local logs to avoid double counting.",
                       "Les JSONL-eksporter fra én mappe. Se Grenser for filnavn. Importer kun forespørsler som mangler i lokale logger for å unngå dobbelttelling."))
                HStack {
                    folder($imports)
                    Button(L("Choose folder…", "Velg mappe…")) { choose($imports, start: imports) }
                }
            }.padding(8)
        }.disabled(model.isDemo)
    }

    @ViewBuilder private func folder(_ url: Binding<URL?>) -> some View {
        if let folder = url.wrappedValue {
            Text(folder.path).truncationMode(.middle).lineLimit(1).help(folder.path)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(L("Show in Finder", "Vis i Finder"), systemImage: "magnifyingglass") {
                NSWorkspace.shared.activateFileViewerSelecting([folder])
            }.labelStyle(.iconOnly).help(L("Show in Finder", "Vis i Finder"))
            Button(L("Turn off", "Slå av")) { url.wrappedValue = nil }
        } else {
            Text(L("Off", "Av")).foregroundStyle(.secondary)
            Spacer()
        }
    }

    private func chooseSyncFolder(_ provider: UsageSyncProvider?) {
        let start = provider == nil ? sync : provider?.startingDirectory()
        var message = L("Choose or create a private subfolder for OpenQuota.",
                        "Velg eller opprett en privat undermappe for OpenQuota.")
        if let provider, start == nil {
            message = L("Locate your \(provider.rawValue) sync folder manually. ",
                        "Finn synkroniseringsmappen for \(provider.rawValue) manuelt. ") + message
        }
        choose($sync, start: start ?? FileManager.default.homeDirectoryForCurrentUser, message: message)
    }

    private func choose(_ url: Binding<URL?>, start: URL?, message: String? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = start
        if let message { panel.message = message }
        if panel.runModal() == .OK, let folder = panel.url { url.wrappedValue = folder }
    }
}
#endif

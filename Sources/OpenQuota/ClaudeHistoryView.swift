#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import OpenQuotaCore

struct ClaudeHistoryView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var recovery = false
    @State private var month: Date?
    @State private var desktop: Bool
    @State private var backups: [URL]
    @State private var skippedFiles = false

    init(model: AppModel) {
        self.model = model
        _desktop = State(initialValue: model.claudeDesktopHistory)
        _backups = State(initialValue: model.isDemo ? [] : model.claudeBackupURLs)
    }

    private var canEdit: Bool { model.spendEnabled && !model.isDemo }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L("Claude history", "Claude-historikk")).font(.title2.bold())
                Spacer()
                Picker(L("View", "Visning"), selection: $recovery) {
                    Text(L("Daily coverage", "Dekning per dag")).tag(false)
                    Text(L("Recovery", "Gjenoppretting")).tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }.padding(.horizontal, 20).padding(.top, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    let coverage = model.claudeCoverage
                    if coverage.problems > 0 {
                        Text(L("Source errors (\(number(coverage.problems))). Check file access and format.",
                               "Kildefeil (\(number(coverage.problems))). Sjekk filtilgang og format."))
                            .foregroundStyle(.orange)
                    }
                    if recovery { sources } else { history(coverage) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }.id(recovery)
            if canEdit, desktop != model.claudeDesktopHistory || backups != model.claudeBackupURLs {
                FormActions(primary: L("Save", "Lagre"), disabled: !canEdit, action: {
                    model.configureClaudeHistory(includeDesktop: desktop, backups: backups)
                    dismiss()
                }, cancel: { dismiss() })
            } else {
                Divider()
                HStack {
                    Spacer()
                    Button(L("Done", "Ferdig")) { dismiss() }.keyboardShortcut(.cancelAction)
                }.padding(12)
            }
        }.frame(width: 600, height: 520).environment(\.locale, Localized.appLocale)
    }

    @ViewBuilder private func history(_ coverage: ClaudeCoverage) -> some View {
        let days = coverage.days
        let total = days.reduce(Decimal.zero) { $0 + Decimal($1.tokens) }
        VStack(alignment: .leading, spacing: 10) {
            Text(L("All days · This Mac and synced history",
                   "Alle dager · Denne Macen og synkronisert historikk")).font(.headline)
            HStack {
                count(.complete, days)
                count(.partial, days)
                count(.missing, days)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(L("Request tokens", "Registrerte tokens")).font(.callout).foregroundStyle(.secondary)
                    Text(days.contains(where: \.hasRequests) ? total.formatted(.number.locale(Localized.appLocale)) : "—")
                        .font(.title2.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                }.accessibilityElement(children: .combine)
            }
            Text(L("Complete means no gaps were detected. Today and uncertain totals are partial. Missing days may simply have been quiet.",
                   "Fullstendig betyr at vi ikke fant hull. Dagens tall og usikre tall er delvise. Dager som mangler kan ha vært uten aktivitet."))
                .font(.callout).foregroundStyle(.secondary)
        }.card(tint: .green, padding: 16)
        if !coverage.cacheTotals.isEmpty || days.contains(where: { $0.cachedTokens != nil }) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(coverage.cacheTotals.indices, id: \.self) { i in
                    LabeledContent(L("Cache \(i + 1) · Lifetime tokens", "Mellomlager \(i + 1) · Tokens totalt"),
                                   value: number(coverage.cacheTotals[i])).monospacedDigit()
                }
                Text(L("Estimates from stats-cache.json can overlap. They never add to request totals or costs.",
                       "Anslag fra stats-cache.json kan overlappe. De legges aldri til i bruks- eller kostnadstall."))
                    .font(.callout).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).card(horizontal: 16, vertical: 12)
        }
        if days.isEmpty {
            Text(L("No daily records yet. Open Recovery to look for older activity.",
                   "Ingen dagstall ennå. Åpne Gjenoppretting for å finne eldre aktivitet.")).foregroundStyle(.secondary)
        } else {
            calendar(days)
        }
    }

    private func count(_ status: ClaudeCoverage.Status, _ days: [ClaudeCoverage.Day]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title(status)).font(.callout).foregroundStyle(.secondary)
            Text(number(days.count { $0.status == status })).font(.title2.bold()).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    private func title(_ status: ClaudeCoverage.Status) -> String {
        switch status {
        case .complete: L("Complete", "Fullstendig")
        case .partial: L("Partial", "Delvis")
        case .missing: L("Missing", "Mangler")
        }
    }

    @ViewBuilder private func calendar(_ days: [ClaudeCoverage.Day]) -> some View {
        let calendar = Calendar.current
        let groups = Dictionary(grouping: days) { calendar.dateInterval(of: .month, for: $0.date)?.start ?? $0.date }
        let months = groups.keys.sorted()
        if let last = months.indices.last {
            let index = month.flatMap { months.firstIndex(of: $0) } ?? last
            VStack(spacing: 12) {
                HStack {
                    Label(L("Daily tokens", "Tokens per dag"), systemImage: "calendar").font(.headline)
                    Spacer()
                    Button(L("Previous month", "Forrige måned"), systemImage: "chevron.left") {
                        month = months[index - 1]
                    }.labelStyle(.iconOnly).disabled(index == 0).help(L("Previous month", "Forrige måned"))
                    Picker(L("Month", "Måned"), selection: Binding(get: { months[index] }, set: { month = $0 })) {
                        ForEach(months, id: \.self) { date in
                            Text(date, format: .dateTime.month(.wide).year()).tag(date)
                        }
                    }.labelsHidden().fixedSize()
                    Button(L("Next month", "Neste måned"), systemImage: "chevron.right") {
                        month = months[index + 1]
                    }.labelStyle(.iconOnly).disabled(index == last).help(L("Next month", "Neste måned"))
                }
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 9) {
                    GridRow {
                        Text(L("Date", "Dato")).frame(maxWidth: .infinity, alignment: .leading)
                        Text(L("Coverage", "Dekning")).frame(maxWidth: .infinity, alignment: .leading)
                        Text(L("Request tokens", "Registrerte tokens")).gridColumnAlignment(.trailing)
                        Text(L("Cache estimate", "Anslag fra mellomlager")).gridColumnAlignment(.trailing)
                    }.font(.caption).foregroundStyle(.secondary)
                    CardDivider()
                    ForEach((groups[months[index]] ?? []).reversed(), id: \.date) { day in row(day) }
                }.font(.callout).monospacedDigit()
            }.card(horizontal: 16, vertical: 14)
        }
    }

    private func row(_ day: ClaudeCoverage.Day) -> some View {
        let measured = day.hasRequests ? number(day.tokens) : nil
        let estimate = day.cachedTokens.map(number)
        let unavailable = L("Unavailable", "Ikke tilgjengelig")
        return GridRow {
            Text(day.date, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
            Text(title(day.status)).foregroundStyle(day.status == .missing ? Color.secondary : Color.primary)
            Text(measured ?? "—").accessibilityLabel(L("Request tokens ", "Registrerte tokens ") + (measured ?? unavailable))
            Text(estimate ?? "—").foregroundStyle(.secondary)
                .accessibilityLabel(L("Cache estimate ", "Anslag fra mellomlager ") + (estimate ?? unavailable))
        }.accessibilityElement(children: .combine)
    }

    private func number(_ value: Int) -> String { value.formatted(.number.locale(Localized.appLocale)) }

    @ViewBuilder private var sources: some View {
        if !canEdit {
            Text(model.isDemo ? L("Recovery is unavailable in demo mode.", "Gjenoppretting er utilgjengelig i demomodus.")
                 : L("Enable local usage logs in General to recover history.",
                     "Slå på lesing av lokale brukslogger under Generelt for å gjenopprette historikk."))
                .foregroundStyle(.secondary)
        }
        VStack(alignment: .leading, spacing: 12) {
            Toggle(L("Include Claude Desktop and Cowork logs and cached profile statistics",
                     "Ta med logger fra Claude Desktop og Cowork og mellomlagret profilstatistikk"), isOn: $desktop)
            CardDivider()
            HStack {
                Label(L("Extracted backups", "Utpakkede sikkerhetskopier"), systemImage: "folder").font(.headline)
                Spacer()
                Button(L("Add sources…", "Legg til kilder…"), action: choose)
            }
            Text(L("Choose a .claude folder, its projects folder, an extracted home folder or stats-cache.json.",
                   "Velg en .claude-mappe, undermappen projects, en utpakket hjemmemappe eller stats-cache.json."))
            if skippedFiles {
                Text(L("Skipped files other than stats-cache.json.", "Hoppet over andre filer enn stats-cache.json."))
                    .foregroundStyle(.orange)
            }
            ForEach(backups, id: \.self) { url in
                HStack {
                    Text(url.path).lineLimit(1).truncationMode(.middle).help(url.path)
                    Spacer()
                    Button(L("Remove", "Fjern")) { backups.removeAll { $0 == url } }
                        .accessibilityLabel(L("Remove ", "Fjern ") + url.path)
                }
            }
            Text(L("Removing a source stops future reads. Saved usage stays until you choose Delete History in Usage.",
                   "Når du fjerner en kilde, stopper lesingen. Lagret bruk beholdes til du velger Slett historikk under Bruk."))
                .font(.callout).foregroundStyle(.secondary)
        }.card(padding: 16).disabled(!canEdit)
        if model.usageSyncFolder != nil, !model.isDemo {
            Text(model.syncHistory
                 ? L("Folder sync will share recovered usage from all dates.",
                     "Mappesynkronisering deler gjenopprettet bruk fra alle datoer.")
                 : L("Folder sync will share recovered usage from the last 90 days.",
                     "Mappesynkronisering deler gjenopprettet bruk fra de siste 90 dagene."))
                .font(.callout.weight(.medium))
        }
        Text(L("Recovery keeps request fingerprints to match copies. Cache estimates stay on this Mac.",
               "Gjenoppretting beholder fingeravtrykk for å finne kopier. Anslag fra mellomlageret blir på denne Macen."))
            .font(.callout).foregroundStyle(.secondary)
        if !model.syncHistory {
            Text(L("To share older usage, enable history older than 90 days in Usage → Sources & sync.",
                   "Del eldre bruk ved å slå på historikk eldre enn 90 dager under Bruk → Kilder og synkronisering."))
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.folder, .json]
        panel.allowsMultipleSelection = true
        panel.showsHiddenFiles = true
        panel.message = L("Choose backup folders or stats-cache.json files.", "Velg sikkerhetskopimapper eller stats-cache.json-filer.")
        guard panel.runModal() == .OK else { return }
        let valid = panel.urls.filter { $0.hasDirectoryPath || $0.lastPathComponent == "stats-cache.json" }
        skippedFiles = valid.count != panel.urls.count
        for url in valid where !backups.contains(url) { backups.append(url) }
    }
}
#endif
